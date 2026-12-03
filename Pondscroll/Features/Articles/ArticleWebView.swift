//
//  ArticleWebView.swift
//  Pondscroll
//

import SwiftUI
import WebKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The article body, rendered by WebKit.
///
/// A `WKWebView` rather than an `AttributedString`: feed HTML carries images,
/// figures, embeds and tables, and only a real renderer handles them.
///
/// One representable for both platforms — the `WKWebView` setup and the update
/// rule are shared, and only the `UIViewRepresentable` / `NSViewRepresentable`
/// conformance differs.
///
/// **`documentID` decides when to reload, not `html`.** `html` changes whenever
/// the font size does, and reloading for that would drop the reader's scroll
/// position and re-request every image in the article. A typography change goes
/// through `script` instead, which rewrites the CSS custom properties in place.
struct ArticleWebView {

    /// Identity of the body being shown. Changing it reloads; Chunk 8's
    /// original/extracted toggle is a second value for the same article.
    let documentID: String
    let html: String
    /// The article's own URL, so relative image and link paths resolve. Passed
    /// through `webBaseURL` before the load — it comes from the feed, and it
    /// decides the document's origin.
    let baseURL: URL?
    /// Re-applied whenever it changes, without a reload. Carries the theme as
    /// well as the typography, so a light/dark switch doesn't reload either.
    let script: String
    /// How far through the document the reader has scrolled, 0…1, or `nil` for
    /// "nothing to report" — a document shorter than the viewport, or one that
    /// has just started loading.
    ///
    /// A closure rather than a `Binding` because the destination is an
    /// `@Observable` model the reader already owns, and there is nothing here
    /// for a binding to write back into.
    let onProgress: (Double?) -> Void
    /// Where the reader stopped last time, 0…1, or nil for "start at the top".
    ///
    /// **Read when a load starts, not when it finishes.** The value is captured
    /// into the coordinator alongside the document it belongs to, so a restore
    /// applies once per load — a font-size change, which doesn't reload, can't
    /// scroll the reader back to a position they have since moved away from.
    let initialProgress: Double?
    /// The article's title as plain text, for the copy glyph beside the
    /// headline. Carried separately from `html` because the document is the
    /// feed's to shape, and what reaches the pasteboard shouldn't be.
    let copyableTitle: String

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var loadedDocumentID: String?
        /// The base URL the current document was loaded with, so the navigation
        /// policy can tell that document apart from one a feed sent the reader
        /// to. Nil for an article the app couldn't place, which loads as
        /// `about:blank`.
        var loadedBaseURL: URL?
        /// The navigation `loadHTMLString` returned, and the only one the
        /// policy lets happen in place. Cleared once it has been allowed.
        ///
        /// Matching on the URL alone would not do: the base URL comes from the
        /// feed, so a feed that links an article to its own address could have
        /// the reader load the live page in place — the same substitution the
        /// policy exists to prevent, spelled with a URL the policy recognises.
        ///
        /// Compared by identity against `mainFrameNavigation`, which ties the
        /// allowance to this load rather than to "a load is outstanding". A
        /// `<meta http-equiv="refresh">` in the feed's markup — even a
        /// zero-second one aimed at the base URL itself — arrives as a navigation
        /// of its own, never as this one: checked against 27's WebKit before
        /// relying on it (#80).
        var documentLoad: WKNavigation?
        /// The most recent script, re-applied on `didFinish` in case typography
        /// changed while the document was still parsing — `setProperty` before
        /// `documentElement` exists does nothing.
        var latestScript: String?
        var appliedScript: String?
        /// True from a document load starting until it finishes or fails.
        ///
        /// **A script that changes in that window waits for `didFinish`.**
        /// Evaluated straight away, it runs in whatever document is current —
        /// before the load commits, that is the one being replaced — and is lost.
        /// `appliedScript` would still record it, so `didFinish` would see
        /// nothing new to apply. This was #118's second-visit bug: a comic's
        /// image words came from the cache within milliseconds of the reader
        /// being rebuilt, and the stats they carried never reached the page.
        ///
        /// Held as the navigation rather than a flag, so a load that a newer one
        /// cancelled can't end the newer one's wait when its failure arrives.
        var loadingNavigation: WKNavigation?
        var isLoadingDocument: Bool { loadingNavigation != nil }

        private func endLoad(_ navigation: WKNavigation?) {
            if navigation === loadingNavigation { loadingNavigation = nil }
        }
        /// Reassigned on every `sync`, not captured once in `makeCoordinator`:
        /// the representable is a struct SwiftUI rebuilds on each update, so a
        /// closure kept from the first one goes stale.
        ///
        /// **Whatever this captures must not be the web view.**
        /// `WKUserContentController` retains its message handlers strongly and
        /// the configuration is retained by the web view, so a handler that
        /// holds the web view back closes the cycle — one leaked `WKWebView`,
        /// with its whole document, per article opened.
        var onProgress: ((Double?) -> Void)?
        /// The fraction the document being loaded should be scrolled to once it
        /// finishes, taken at the moment the load started and cleared as soon as
        /// it is handed over. Nil means the document opens at the top.
        var pendingRestore: Double?
        /// What the copy glyph beside the headline copies. Reassigned on every
        /// `sync`, like `onProgress`, so it is always the article on screen.
        var copyableTitle = ""

        func userContentController(
            _ controller: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == ReaderDocument.progressHandler else { return }
            // Redundant today and deliberately kept: the user script is
            // installed `forMainFrameOnly: true` and content JS is off in every
            // frame type, so the main frame is the only thing that can post
            // here. It is also the only check that would still stand if content
            // JS were ever re-enabled, which would otherwise put a bridge to
            // this handler in a subframe at a feed-chosen origin.
            guard message.frameInfo.isMainFrame else { return }
            // `postMessage` hands over an `NSNumber` for a JS number. Anything
            // else means the document sent something the script didn't write.
            guard let value = message.body as? Double else { return }
            onProgress?(value)
        }

        /// The `async` form of the decision handler rather than the
        /// completion-handler one: WebKit annotates that block
        /// `WK_SWIFT_UI_ACTOR`, and a signature that doesn't match exactly is
        /// silently never called rather than being a compile error.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            // The decision itself is `ArticleWebView.policy`, which is pure
            // and exhaustively tested. Everything left here is the part that
            // needs WebKit: reading the action, and acting on the answer.
            let targetFrame: ArticleWebView.TargetFrame
            switch navigationAction.targetFrame {
            case .some(let frame): targetFrame = frame.isMainFrame ? .main : .subframe
            case .none: targetFrame = .newWindow
            }

            switch ArticleWebView.policy(
                navigationType: navigationAction.navigationType,
                targetFrame: targetFrame,
                to: navigationAction.request.url,
                base: loadedBaseURL,
                awaitingDocumentLoad: documentLoad != nil
                    && navigationAction.mainFrameNavigation === documentLoad
            ) {
            case .allow:
                return .allow
            case .allowDocumentLoad:
                documentLoad = nil
                return .allow
            case .openExternally(let url):
                Self.openExternally(url)
                return .cancel
            case .copyTitle:
                copyTitle(in: webView)
                return .cancel
            case .block:
                return .cancel
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            endLoad(navigation)
            // The restore first, so the document is already heading for the
            // right offset while any restyling is applied on top of it.
            if let pendingRestore {
                self.pendingRestore = nil
                webView.evaluateJavaScript(
                    ReaderDocument.restoreScript(progress: pendingRestore),
                    completionHandler: nil
                )
            }
            guard let latestScript, latestScript != appliedScript else { return }
            appliedScript = latestScript
            webView.evaluateJavaScript(latestScript, completionHandler: nil)
        }

        /// A failed load has no document to apply anything to, but it must not
        /// leave scripts held back for one that will never finish.
        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: any Error
        ) {
            endLoad(navigation)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            endLoad(navigation)
        }

        /// Puts the article's title on the pasteboard (#86).
        ///
        /// The title Swift holds, never text read out of the document: the
        /// feed can plant the copy link in its own markup, and this way that
        /// buys it nothing but a second copy button.
        private func copyTitle(in webView: WKWebView) {
            guard !copyableTitle.isEmpty else { return }
            #if canImport(UIKit)
            UIPasteboard.general.string = copyableTitle
            #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copyableTitle, forType: .string)
            #endif
            webView.evaluateJavaScript(ReaderDocument.copiedScript, completionHandler: nil)
            // The checkmark is the sighted confirmation; this is VoiceOver's.
            AccessibilityNotification.Announcement("Title copied").post()
        }

        private static func openExternally(_ url: URL) {
            // A feed supplies this URL, and the system opener hands whatever it
            // gets to whichever app registered the scheme — so a feed would be
            // choosing which app the reader's tap launches. On macOS the sink
            // is `NSWorkspace.open`, which acts on `file://` as well: opening
            // local documents in their default application, and launching
            // applications outright.
            //
            // One rule, `isWebURL`, covers every route this input takes out of
            // the document: the headline link and article-body links here, and
            // the share sheet in `ArticleReaderView.shareButton`.
            guard ArticleWebView.isWebURL(url) else { return }
            #if canImport(UIKit)
            UIApplication.shared.open(url)
            #elseif canImport(AppKit)
            NSWorkspace.shared.open(url)
            #endif
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The document's base URL, narrowed to the two web schemes.
    ///
    /// The article's URL arrives from the feed through `decodeLenientURL`,
    /// which is a bare `URL(string:)` — any scheme, any host. `loadHTMLString`
    /// takes that value as the document's *origin*, so left unfiltered a feed
    /// would name the origin its own markup loads and links resolve against.
    /// Nil is the safe fallback: relative paths stop resolving, which is the
    /// right outcome for a link the app can't place anyway.
    static func webBaseURL(_ url: URL?) -> URL? {
        guard let url, Self.isWebURL(url) else { return nil }
        return url
    }

    /// Whether a feed-supplied URL is one the app will act on.
    ///
    /// The single rule behind both the base URL and the external opener: an
    /// article link is a web address, and every other scheme reaching either
    /// sink is a feed naming an origin or picking an app to launch. Case is
    /// folded because RFC 3986 makes the scheme case-insensitive and a feed is
    /// free to spell it either way.
    /// `nonisolated` because `ReaderDocument` builds its markup off the main
    /// actor; the representable conformance would otherwise isolate this.
    nonisolated static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// What the reader does with a navigation WebKit is asking about.
    ///
    /// `nonisolated`, like the policy that produces it: the enclosing
    /// representable is `@MainActor`, so a nested type's synthesized
    /// conformances inherit that isolation and a nonisolated caller — the
    /// policy itself, or a test suite off the main actor — could not compare
    /// two of these.
    nonisolated enum Route: Equatable {
        /// Not the reader's business — a subframe.
        case allow
        /// The `loadHTMLString` the reader itself started.
        case allowDocumentLoad
        /// A tapped link, which leaves for the browser.
        case openExternally(URL)
        /// A tap on the copy glyph beside the headline: the title goes on the
        /// pasteboard, and nothing navigates.
        case copyTitle
        /// A navigation nobody asked for: cancelled, and nothing opened.
        case block
    }

    /// Which frame a navigation is aimed at, as the policy needs to see it.
    ///
    /// `WKNavigationAction.targetFrame` is an optional `WKFrameInfo`, and a
    /// test cannot stand one up — the class has no useful initialiser. Naming
    /// the three cases makes the whole cross product reachable, and `nil`
    /// meaning *new window* rather than *no frame* is worth spelling out: it
    /// is the one that used to be misread as a tap.
    /// `nonisolated` for the same reason `route` is: `ArticleWebView` is a
    /// `@MainActor` representable, so a nested type's synthesized conformances
    /// inherit that isolation and the pure policy could not compare one.
    nonisolated enum TargetFrame: Equatable, CaseIterable {
        /// The frame the article itself is in.
        case main
        /// An `<iframe>` in the feed's markup.
        case subframe
        /// No target frame at all — `target="_blank"`, link or form.
        case newWindow
    }

    /// Where a navigation goes: in place, or out to the browser.
    ///
    /// Separate from the delegate method so a test can assert the policy
    /// without a `WKNavigationAction` to stand up or a browser to launch.
    ///
    /// **The rule is an allow-list on purpose.** Testing instead for the
    /// navigation types known to be outbound — `.linkActivated` and a nil
    /// target frame — was too narrow: a `<meta http-equiv="refresh">` in the
    /// feed's own markup arrives as `.other` on the main frame, so a feed could
    /// replace the article with a page of its choosing, inside a reader that
    /// shows no address bar and still names the feed above it. A form on that
    /// page then submitted as `.formSubmitted`, which the same gap allowed.
    /// Naming the one navigation that may stay covers those two, client-side
    /// redirects, and whatever navigation type WebKit adds next.
    ///
    /// That one navigation is matched on the *resolved* URL, because that is
    /// what WebKit asks about: `loadHTMLString` against a base of
    /// `https://example.com` navigates to `https://example.com/`, and
    /// cancelling a document's own load would leave the reader blank. A nil
    /// base — an article link `webBaseURL` won't place — loads `about:blank`.
    /// It is also matched only when `awaitingDocumentLoad` says the action
    /// belongs to the app's own load — the delegate derives that from
    /// `mainFrameNavigation` — since the base URL is itself the feed's to choose.
    ///
    /// **Only a tap leaves for the browser.** Handing every cancelled
    /// navigation to `openExternally` would trade a page the feed opens inside
    /// the reader for one it opens in Safari, unprompted, the moment an article
    /// is scrolled past. What the reader didn't ask for simply doesn't happen.
    nonisolated static func route(
        to url: URL?,
        navigationType: WKNavigationType,
        tappedLink: Bool,
        isMainFrame: Bool,
        base: URL?,
        awaitingDocumentLoad: Bool
    ) -> Route {
        // **A submission never proceeds, whatever frame it names.** The
        // reader has no form of its own — credential entry is a native
        // `SecureField` — so every one of these is a form in feed markup, and
        // there is no target that makes one legitimate. A `target` naming a
        // hidden `<iframe>` in the same document posts anywhere it likes while
        // the main frame never moves, so nothing on screen changes; a
        // `target="_blank"` reports no target frame at all and used to be
        // misread as a tap, which handed the typed data to the system browser
        // in a query string. Refusing first, before the frame is even looked
        // at, is what makes "what the reader types does not leave" a property
        // of this function rather than a conclusion drawn from three branches.
        //
        // `.formResubmitted` is the back-forward replay of one, and it is
        // refused for the same reason and one more: arriving with no target
        // frame, it is not a submission by *type* to the tapped-link test, so
        // it used to be classed as a tap and handed to the system browser —
        // with a GET form's fields still in the query string. Nothing can
        // reach it while submissions are refused, since there is then never a
        // submission to replay, and that is exactly why it costs nothing to
        // say so here rather than rely on it.
        guard navigationType != .formSubmitted, navigationType != .formResubmitted else {
            return .block
        }
        // A subframe loading its own content is the feed's business: an
        // `<iframe>` is markup, not a navigation away from the article, and
        // cancelling it would break embeds an article legitimately has.
        guard isMainFrame else { return .allow }
        // Nothing to route and nothing to open. WebKit does not navigate the
        // main frame to a request with no URL.
        guard let url else { return .allow }
        if awaitingDocumentLoad, isLoadedDocument(url, base: base) { return .allowDocumentLoad }
        return tappedLink ? .openExternally(url) : .block
    }

    private nonisolated static func isLoadedDocument(_ url: URL, base: URL?) -> Bool {
        guard let base else { return url.absoluteString == "about:blank" }
        return resolvedForm(url) == resolvedForm(base)
    }

    /// A URL in the form WebKit navigates to, which spells the empty path of a
    /// bare-host address `/`.
    private nonisolated static func resolvedForm(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url.absoluteString
        }
        if components.path.isEmpty { components.path = "/" }
        return components.url?.absoluteString ?? url.absoluteString
    }

    /// The whole navigation decision, from what WebKit hands the delegate to
    /// what the reader does about it.
    ///
    /// `route` is the policy's core and stays as it is. This is the part that
    /// used to live inline in `decidePolicyFor`, and it is here because it is
    /// not bookkeeping: deriving `tappedLink` from the navigation type and a
    /// *nil* target frame is the step that once handed a `target="_blank"`
    /// form to the system browser with the typed data in its query string, and
    /// the scheme gate below is what keeps a feed from choosing which app a
    /// tap launches. Neither was reachable from a test while it sat in a
    /// delegate method that needs a `WKNavigationAction`.
    ///
    /// The scheme check restates `openExternally`'s own guard rather than
    /// replacing it. Two copies of one rule is the right number here: this one
    /// makes the allow-list total — every input maps to a `Route` that is safe
    /// on its face — and the one at the sink still holds if some future caller
    /// reaches it another way.
    nonisolated static func policy(
        navigationType: WKNavigationType,
        targetFrame: TargetFrame,
        to url: URL?,
        base: URL?,
        awaitingDocumentLoad: Bool
    ) -> Route {
        let decision = route(
            to: url,
            navigationType: navigationType,
            // A nil target frame is a new window rather than a subframe, and
            // that leaves the article as surely as a main-frame navigation
            // does — a `target="_blank"` link is the ordinary way to get one.
            //
            // A *form* with `target="_blank"` arrives the same way and is not
            // a tap. `route` refuses every submission before it looks at the
            // frame, so this clause no longer decides anything on its own —
            // it is kept because "a submission is not a tap" is a fact about
            // this derivation rather than about that guard, and the two should
            // not have to agree for the answer to be right.
            tappedLink: navigationType == .linkActivated
                || (targetFrame == .newWindow && navigationType != .formSubmitted),
            isMainFrame: targetFrame != .subframe,
            base: base,
            awaitingDocumentLoad: awaitingDocumentLoad
        )
        guard case .openExternally(let target) = decision else { return decision }
        // The copy glyph is a link so that it can be tapped with content
        // JavaScript off, and derived from `.openExternally` so that it takes
        // exactly a tap's conditions: the main frame or a new window, and never
        // a submission or a navigation nobody asked for.
        if target == ReaderDocument.copyTitleURL { return .copyTitle }
        // A feed supplies the URL and the system opener hands whatever it gets
        // to whichever app registered the scheme, so a tap on `file://` or
        // `shortcuts://` is a feed picking what launches. Nothing opens.
        return isWebURL(target) ? decision : .block
    }

    /// Built here rather than inline in `makeWebView` so a test can assert on
    /// the security-relevant flags without standing up a `WKWebView`.
    @MainActor
    static func makeConfiguration(_ coordinator: Coordinator) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        // Feed bodies pull images and embeds from third-party hosts. Nothing
        // they set needs to outlive the read, and the same choice is made for
        // Chunk 8's extraction web view.
        configuration.websiteDataStore = .nonPersistent()
        // Feed HTML is untrusted markup, and its own scripting has no business
        // running — the same rule `LocalReadability` applies to the same
        // content. Without this the feed both authors the script and, through
        // the base URL, picks the origin it runs in.
        //
        // *Content* JavaScript only: the progress user script, the restore and
        // the typography restyle all run through `WKUserScript` /
        // `evaluateJavaScript` and are unaffected, as are images, tables and
        // relative-path resolution.
        //
        // Embeds are **not** in that list, whatever an earlier version of this
        // comment said. This is `defaultWebpagePreferences`, so it reaches
        // every frame in the document rather than the main one — a subframe's
        // scripting is off too, which is why no video player and no other
        // embed that is a script wearing an `<iframe>` could ever run here.
        // #66 is that meeting a YouTube embed and producing the provider's own
        // "enable JavaScript" error card mid-article.
        //
        // #67 is the answer, and it is not here: **no `<iframe>` reaches this
        // web view at all any more.** `HTMLSanitizer` replaces every one with
        // an `EmbedPlaceholder` card during sanitization. That is a privacy
        // control as much as a presentation one — a frame that loads hands the
        // reader's IP address to whoever it points at, on open, for a box that
        // could never render — so relaxing this line would no longer bring
        // embeds back on its own, and shouldn't be attempted as a way to.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // Global Privacy Control: every request this document makes — the
        // images and other subresources a feed points at third-party hosts —
        // carries `Sec-GPC: 1`. The header is the whole of the benefit;
        // `navigator.globalPrivacyControl` is set too, but with content
        // scripting off nothing here can read it. `defaultWebpagePreferences`
        // again, so it covers every frame and every subresource.
        //
        // Referrers are deliberately left alone, and `overrideReferrer` is
        // not the next step: `EmbedPlaceholder` records why — hosts that check
        // the referrer to stop hotlinking stop serving the article's images.
        configuration.defaultWebpagePreferences.globalPrivacyControlEnabled = true
        #if canImport(UIKit)
        configuration.allowsInlineMediaPlayback = true
        #endif

        // The reading progress meter's measuring half.
        //
        // A `WKUserScript` rather than a line in `ReaderDocument.html`, because
        // a user script re-runs on every navigation — so the full-text toggle's
        // reload gets it back without the document carrying it and without
        // `documentID` having to know this exists.
        //
        // JavaScript rather than KVO on `scrollView.contentOffset`: that scroll
        // view is iOS-only, macOS exposes no equivalent, and this file's whole
        // reason for existing is one code path for both.
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: ReaderDocument.progressScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.add(coordinator, name: ReaderDocument.progressHandler)

        return configuration
    }

    @MainActor
    private func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: Self.makeConfiguration(coordinator))
        webView.navigationDelegate = coordinator
        // Off deliberately: a horizontal swipe belongs to the navigation stack's
        // left-edge pop, not to WebKit's history.
        webView.allowsBackForwardNavigationGestures = false

        #if canImport(UIKit)
        // Without this the web view paints white for a frame before the document
        // applies its own background, which reads as a flash in dark mode.
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #endif

        return webView
    }

    @MainActor
    private func sync(_ webView: WKWebView, _ coordinator: Coordinator) {
        #if canImport(UIKit)
        webView.underPageBackgroundColor = UIColor(Palette.background)
        #elseif canImport(AppKit)
        webView.underPageBackgroundColor = NSColor(Palette.background)
        #endif

        coordinator.latestScript = script
        coordinator.onProgress = onProgress
        coordinator.copyableTitle = copyableTitle

        guard coordinator.loadedDocumentID == documentID else {
            coordinator.loadedDocumentID = documentID
            coordinator.pendingRestore = initialProgress
            // `html` already carries the current typography inline, so the first
            // paint is correct without waiting for the script.
            coordinator.appliedScript = script
            // Blanked here rather than in the model's `open`, because this is
            // the one place that knows a reload is starting. The progress
            // script can't report until `.atDocumentEnd`, and without this the
            // meter holds the last article's position across that gap.
            //
            // **Deferred, not written inline.** `sync` runs from
            // `updateUIView`, and the meter reads this value in the very body
            // being updated — writing it here is SwiftUI's "modifying state
            // during view update". A hop to the next turn is still far ahead of
            // `.atDocumentEnd`, so nothing races.
            let onProgress = onProgress
            Task { onProgress(nil) }
            // Recorded beside the load, because the navigation policy allows
            // exactly this document to happen in place and sends every other
            // main-frame navigation out to the browser.
            let documentBase = Self.webBaseURL(baseURL)
            coordinator.loadedBaseURL = documentBase
            let load = webView.loadHTMLString(html, baseURL: documentBase)
            coordinator.documentLoad = load
            coordinator.loadingNavigation = load
            return
        }

        // `latestScript` is already set, and `didFinish` applies it.
        guard !coordinator.isLoadingDocument else { return }
        guard coordinator.appliedScript != script else { return }
        coordinator.appliedScript = script
        webView.evaluateJavaScript(script, completionHandler: nil)
    }
}

#if canImport(UIKit)

extension ArticleWebView: UIViewRepresentable {

    func makeUIView(context: Context) -> WKWebView {
        makeWebView(context.coordinator)
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        sync(webView, context.coordinator)
    }
}

#elseif canImport(AppKit)

extension ArticleWebView: NSViewRepresentable {

    func makeNSView(context: Context) -> WKWebView {
        makeWebView(context.coordinator)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        sync(webView, context.coordinator)
    }
}

#endif
