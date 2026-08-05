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
    /// The article's own URL, so relative image and link paths resolve.
    let baseURL: URL?
    /// Re-applied whenever it changes, without a reload. Carries the theme as
    /// well as the typography, so a light/dark switch doesn't reload either.
    let script: String

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedDocumentID: String?
        /// The most recent script, re-applied on `didFinish` in case typography
        /// changed while the document was still parsing — `setProperty` before
        /// `documentElement` exists does nothing.
        var latestScript: String?
        var appliedScript: String?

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
            guard let latestScript, latestScript != appliedScript else { return }
            appliedScript = latestScript
            webView.evaluateJavaScript(latestScript, completionHandler: nil)
        }

        private static func openExternally(_ url: URL) {
            #if canImport(UIKit)
            UIApplication.shared.open(url)
            #elseif canImport(AppKit)
            NSWorkspace.shared.open(url)
            #endif
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    private func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Feed bodies pull images and embeds from third-party hosts. Nothing
        // they set needs to outlive the read, and the same choice is made for
        // Chunk 8's extraction web view.
        configuration.websiteDataStore = .nonPersistent()
        #if canImport(UIKit)
        configuration.allowsInlineMediaPlayback = true
        #endif

        let webView = WKWebView(frame: .zero, configuration: configuration)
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

        guard coordinator.loadedDocumentID == documentID else {
            coordinator.loadedDocumentID = documentID
            // `html` already carries the current typography inline, so the first
            // paint is correct without waiting for the script.
            coordinator.appliedScript = script
            webView.loadHTMLString(html, baseURL: baseURL)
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
