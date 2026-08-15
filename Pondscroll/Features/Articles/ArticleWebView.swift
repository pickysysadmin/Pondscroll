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

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var loadedDocumentID: String?
        /// The most recent script, re-applied on `didFinish` in case typography
        /// changed while the document was still parsing — `setProperty` before
        /// `documentElement` exists does nothing.
        var latestScript: String?
        var appliedScript: String?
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

        func userContentController(
            _ controller: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == ReaderDocument.progressHandler else { return }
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
            // The first load is `loadHTMLString`, which arrives as `.other`.
            // Anything the reader taps leaves the article, and following it
            // in place would strand the user in a browser with no address bar
            // and an X button that pops to the list.
            let isOutbound = navigationAction.navigationType == .linkActivated
                || navigationAction.targetFrame == nil
            guard isOutbound, let url = navigationAction.request.url else { return .allow }
            Self.openExternally(url)
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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

        private static func openExternally(_ url: URL) {
            // A feed supplies this URL, and the system opener hands whatever it
            // gets to whichever app registered the scheme — so a feed would be
            // choosing which app the reader's tap launches. On macOS the sink
            // is `NSWorkspace.open`, which acts on `file://` as well: opening
            // local documents in their default application, and launching
            // applications outright.
            //
            // One guard here covers both routes the same input takes out of the
            // document: the headline link and every link in the article body.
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
        // `evaluateJavaScript` and are unaffected, as are images, embeds,
        // tables and relative-path resolution.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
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
            webView.loadHTMLString(html, baseURL: Self.webBaseURL(baseURL))
            return
        }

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
