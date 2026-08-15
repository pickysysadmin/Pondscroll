//
//  ArticleWebViewTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import WebKit
@testable import Pondscroll

/// The reader web view's security posture. Both halves of what a feed controls
/// meet here: the body is `ItemDTO.contentHTML` verbatim and the base URL is
/// the item's link, so the configuration is what decides whether that markup
/// gets to run and, if it did, where.
@Suite("Article web view")
struct ArticleWebViewTests {

    @Test("Only the web schemes survive as a base URL")
    func webBaseURLKeepsWebSchemes() {
        #expect(
            ArticleWebView.webBaseURL(URL(string: "https://example.com/a"))
                == URL(string: "https://example.com/a")
        )
        #expect(
            ArticleWebView.webBaseURL(URL(string: "http://example.com/a"))
                == URL(string: "http://example.com/a")
        )
        // Scheme comparison is case-insensitive per RFC 3986, and a feed is
        // free to spell it either way.
        #expect(ArticleWebView.webBaseURL(URL(string: "HTTPS://example.com/a")) != nil)
    }

    @Test("A feed cannot name a non-web origin")
    func webBaseURLRejectsEverythingElse() {
        // `decodeLenientURL` is a bare `URL(string:)`, so each of these reaches
        // `Article.url` intact if the feed sends it.
        for candidate in [
            "file:///Applications/",
            "data:text/html,<p>x</p>",
            "javascript:void(0)",
            "shortcuts://run-shortcut?name=x",
            "mailto:someone@example.com"
        ] {
            #expect(
                ArticleWebView.webBaseURL(URL(string: candidate)) == nil,
                "\(candidate) should not become the document's origin"
            )
        }
        #expect(ArticleWebView.webBaseURL(nil) == nil)
    }

    @Test("Only the web schemes reach the system opener")
    func externalOpenerKeepsWebSchemes() {
        // `openExternally` guards on this, so what it admits is what a tap on a
        // feed-supplied link is allowed to hand to `UIApplication.open` /
        // `NSWorkspace.open`.
        #expect(ArticleWebView.isWebURL(URL(string: "https://example.com/a")!))
        #expect(ArticleWebView.isWebURL(URL(string: "http://example.com/a")!))
        #expect(ArticleWebView.isWebURL(URL(string: "HTTPS://example.com/a")!))
    }

    @Test("A feed cannot pick which app a tap launches")
    func externalOpenerRefusesEverythingElse() {
        // Each of these is a registered handler on one platform or the other,
        // and `NSWorkspace.open` acts on `file://` — opening local documents in
        // their default application and launching installed applications.
        for candidate in [
            "file:///Applications/",
            "file:///Applications/Calculator.app",
            "shortcuts://run-shortcut?name=x",
            "tel:+15555550100",
            "facetime://someone@example.com",
            "mailto:someone@example.com",
            "javascript:void(0)",
            "data:text/html,<p>x</p>",
            "example.com/no-scheme"
        ] {
            #expect(
                ArticleWebView.isWebURL(URL(string: candidate)!) == false,
                "\(candidate) should not reach the system opener"
            )
        }
    }

    @MainActor
    @Test("The feed's own JavaScript does not run")
    func configurationDisablesContentJavaScript() {
        let configuration = ArticleWebView.makeConfiguration(ArticleWebView.Coordinator())
        #expect(configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
        #expect(configuration.websiteDataStore.isPersistent == false)
    }

    @MainActor
    @Test("Disabling content JavaScript leaves the app's own scripts in place")
    func configurationKeepsTheProgressScript() {
        // `allowsContentJavaScript` governs the *content's* scripting only, so
        // the meter, the restore and the typography restyle are unaffected —
        // this is the assertion that says so if the flag is ever widened.
        let configuration = ArticleWebView.makeConfiguration(ArticleWebView.Coordinator())
        let scripts = configuration.userContentController.userScripts
        #expect(scripts.count == 1)
        #expect(scripts.first?.source == ReaderDocument.progressScript)
    }
}
