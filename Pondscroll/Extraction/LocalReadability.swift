//
//  LocalReadability.swift
//  Pondscroll
//

import Foundation
import WebKit

/// Mozilla Readability, run on this device.
///
/// The article page is fetched with `URLSession` and then handed to an offscreen
/// `WKWebView` as a string with the article's own URL as the base, so relative
/// images and links resolve. A real DOM is required — Readability walks the tree
/// scoring nodes — which is why this is a web view and not `JSContext`.
///
/// **The page's own JavaScript never runs.** `allowsContentJavaScript` is off, so
/// only the script this app injects executes; combined with a non-persistent
/// `WKWebsiteDataStore` — matching the reader's — an extraction can neither read
/// nor leave behind cookies or site storage.
///
/// **Deliberately not an `ArticleExtracting` conformance.** That protocol is
/// `Sendable` and `nonisolated`, which suits the remote services because they're
/// value types over `URLSession`. This has to stay on the main actor for the
/// whole of its work, since `WKWebView` does, and pretending otherwise would put
/// a hop in the middle of a load. `FullTextExtractor` calls it directly.
@MainActor
final class LocalReadabilityExtractor {

    /// A page that hasn't finished in this long isn't going to. Without a
    /// ceiling a wedged load leaves the reader's spinner turning forever, and
    /// Chunk 6 already learned that a `didFinish` that never arrives hangs
    /// rather than fails.
    static let timeout: Duration = .seconds(30)

    private let session: URLSession

    /// Held for the lifetime of one extraction. A `WKWebView` that goes out of
    /// scope mid-load stops loading, and nothing else retains this one — it is
    /// never in a view hierarchy.
    private var webView: WKWebView?
    private var loader: LoadObserver?

    init(session: URLSession = .keepingNothing) {
        self.session = session
    }

    /// The `https` rule and the private-address rule are both applied here, and
    /// then again by `PublicHostRedirectPolicy` on every hop — the URL comes
    /// from the feed, so the only URL this has actually vetted is the first one.
    func extract(from url: URL) async throws -> ExtractedArticle {
        try await PrivateNetworkGuard.validate(url)

        let script = try await BundledReadability.script()
        let html = try await fetchPage(url)
        return try await parse(html: html, baseURL: url, script: script)
    }

    // MARK: - Fetching

    private func fetchPage(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        // Plenty of publishers serve a stub or a challenge page to a client that
        // doesn't look like a browser, and the point of this request is to get
        // the same HTML a browser would.
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        // A fresh policy per fetch: it records the hop it refused, and that is
        // about this fetch rather than about the extractor.
        let redirectPolicy = PublicHostRedirectPolicy()
        // Bounded rather than buffered whole: the URL came from the feed and the
        // page at it chooses its own length. `BoundedResponse` also makes the
        // `HTTPURLResponse` check, for the reason it documents there.
        //
        // Its own cookies, for this page only. See `withOwnCookies`.
        let pageSession = session.withOwnCookies()
        defer { pageSession.finishTasksAndInvalidate() }
        let (data, http) = try await BoundedResponse.data(
            for: request,
            on: pageSession,
            delegate: redirectPolicy
        )
        // The redirect policy refuses a hop by stopping the chain, which hands
        // back the redirect itself. A redirect it allowed was followed and never
        // arrives here, so a 3xx at this point is one that was refused.
        guard !(300..<400).contains(http.statusCode) else {
            throw ExtractionError.blockedRedirect(redirectPolicy.refusedHost ?? "")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ExtractionError.httpFailure(status: http.statusCode)
        }

        // The declared encoding first, then UTF-8, then Latin-1 — which cannot
        // fail and is what a browser falls back to. Decoding a Windows-1252 page
        // as UTF-8 loses every accented character in it.
        if let name = http.textEncodingName {
            let encoding = CFStringConvertEncodingToNSStringEncoding(
                CFStringConvertIANACharSetNameToEncoding(name as CFString)
            )
            if encoding != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(rawValue: encoding)) {
                return text
            }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .isoLatin1) { return text }
        throw ExtractionError.malformedResponse("the page's text couldn't be decoded")
    }

    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    // MARK: - Parsing

    /// The flags every extraction web view starts with, apart so a test can
    /// assert on them — as `ArticleWebView.makeConfiguration` is for the
    /// reader's. The content blocker is added by `parse`, since compiling it
    /// is asynchronous.
    static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Only the injected script runs. `evaluateJavaScript` is unaffected by
        // this — it is the *content's* JavaScript that's disabled.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // `Sec-GPC: 1` on anything the page does fetch. The blocker below
        // normally leaves nothing to fetch, but its compile failure is
        // swallowed and degrades to subresources loading — and then they
        // carry the opt-out, as the reader's do.
        configuration.defaultWebpagePreferences.globalPrivacyControlEnabled = true
        return configuration
    }

    private func parse(html: String, baseURL: URL, script: String) async throws -> ExtractedArticle {
        let configuration = Self.makeConfiguration()
        // Readability needs the DOM and nothing else, so every subresource the
        // page asks for is blocked: no images, no fonts, no trackers, no ad
        // frames. It is faster as well as quieter — reading an article's text
        // shouldn't announce itself to a dozen third parties. The document
        // itself arrives via `loadHTMLString` and is not a URL load, so a
        // blanket rule can't block it.
        if let blocker = await Self.subresourceBlocker() {
            configuration.userContentController.add(blocker)
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        let observer = LoadObserver()
        webView.navigationDelegate = observer
        self.webView = webView
        self.loader = observer
        defer {
            self.webView = nil
            self.loader = nil
        }

        webView.loadHTMLString(html, baseURL: baseURL)
        try await observer.wait(for: Self.timeout)

        let value = try await evaluate(script + "\n" + Self.parseScript, in: webView)
        guard let json = value, let data = json.data(using: .utf8) else {
            throw ExtractionError.scriptFailed("the extractor returned nothing")
        }

        let result: ScriptResult
        do {
            result = try JSONDecoder().decode(ScriptResult.self, from: data)
        } catch {
            throw ExtractionError.scriptFailed(error.localizedDescription)
        }
        if let error = result.error {
            throw error == "no-article"
                ? ExtractionError.noArticleFound
                : ExtractionError.scriptFailed(error)
        }

        let article = ExtractedArticle(
            html: result.content ?? "",
            title: result.title,
            byline: result.byline
        )
        guard !article.isEmpty else { throw ExtractionError.noArticleFound }
        return article
    }

    /// Narrowed to `String?` rather than `Any?` on the way out of the closure:
    /// `Any?` isn't `Sendable`, so resuming a continuation with one is a data
    /// race under strict concurrency. The script always returns a JSON string
    /// anyway.
    private func evaluate(_ script: String, in webView: WKWebView) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { value, error in
                if let error {
                    continuation.resume(
                        throwing: ExtractionError.scriptFailed(error.localizedDescription)
                    )
                } else {
                    continuation.resume(returning: value as? String)
                }
            }
        }
    }

    /// Readability mutates the document it's given, so it gets a clone — the
    /// original stays intact in case anything else needs it. Everything is
    /// wrapped so a throw comes back as JSON rather than as an opaque
    /// `WKErrorDomain` code.
    private static let parseScript = """
        (function () {
          try {
            var parsed = new Readability(document.cloneNode(true)).parse();
            if (!parsed) { return JSON.stringify({ error: "no-article" }); }
            return JSON.stringify({
              content: parsed.content,
              title: parsed.title,
              byline: parsed.byline
            });
          } catch (e) {
            return JSON.stringify({ error: String(e) });
          }
        })()
        """

    /// Compiled once per launch and reused. Compilation is a real cost — WebKit
    /// builds a bytecode program from the JSON — and it would otherwise be paid
    /// on every extraction.
    private static var cachedBlocker: WKContentRuleList?

    private static func subresourceBlocker() async -> WKContentRuleList? {
        if let cachedBlocker { return cachedBlocker }
        let rules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#
        // A failure here degrades to "subresources load", not to "extraction
        // breaks", so it's swallowed rather than surfaced.
        let list = try? await WKContentRuleListStore.default()?.compileContentRuleList(
            forIdentifier: "ca.pickysysadmin.Pondscroll.extraction.blockAll",
            encodedContentRuleList: rules
        )
        cachedBlocker = list
        return list
    }

    private struct ScriptResult: Decodable {
        let content: String?
        let title: String?
        let byline: String?
        let error: String?
    }
}

// MARK: - Load observer

/// Turns `didFinish` / `didFail` into one awaitable call with a ceiling on it.
@MainActor
private final class LoadObserver: NSObject, WKNavigationDelegate {

    private var continuation: CheckedContinuation<Void, any Error>?
    private var outcome: Result<Void, any Error>?
    /// Spent by the `loadHTMLString` this observer was made for, so the
    /// navigation policy can tell that load from one the page asked for.
    private var awaitingDocumentLoad = true

    /// Resolves on the first of: load finished, load failed, or the timeout.
    func wait(for timeout: Duration) async throws {
        let waiting = Task { @MainActor in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                // The load can finish before this runs, so a stored outcome is
                // replayed rather than waited for.
                if let outcome {
                    continuation.resume(with: outcome)
                } else {
                    self.continuation = continuation
                }
            }
        }

        let timer = Task { @MainActor in
            try await Task.sleep(for: timeout)
            self.finish(.failure(ExtractionError.timedOut))
        }
        defer { timer.cancel() }

        try await waiting.value
    }

    private func finish(_ result: Result<Void, any Error>) {
        guard outcome == nil else { return }
        outcome = result
        continuation?.resume(with: result)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: any Error
    ) {
        finish(.failure(ExtractionError.scriptFailed(error.localizedDescription)))
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        finish(.failure(ExtractionError.scriptFailed(error.localizedDescription)))
    }

    /// Belt to the content blocker's braces: the only navigation this web view
    /// is allowed is the main-frame `loadHTMLString` that starts it. A page that
    /// tries to navigate elsewhere — a meta refresh, a subframe — is refused
    /// rather than followed.
    ///
    /// **Counted, not typed.** Matching `.other` on the main frame described
    /// the starting load but also described a `<meta http-equiv="refresh">` in
    /// the feed's markup, which arrives the same way — so the extractor would
    /// have fetched the page that refresh named and handed Readability *its*
    /// text as the article. The subresource blocker doesn't cover it: a
    /// top-level document is not a subresource. One allowance, spent by the
    /// load this observer was made for, is the rule that says what was meant.
    ///
    /// The `async` form, matching Chunk 6's finding: WebKit annotates the
    /// completion-handler block `WK_SWIFT_UI_ACTOR`, and a signature that
    /// doesn't match it exactly compiles and is then never called.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard awaitingDocumentLoad,
              navigationAction.navigationType == .other,
              navigationAction.targetFrame?.isMainFrame == true
        else { return .cancel }
        awaitingDocumentLoad = false
        return .allow
    }
}
