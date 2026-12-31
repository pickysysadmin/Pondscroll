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

    // THREAT-MODEL I7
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

    // THREAT-MODEL I6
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

    @Test("The document the reader loaded is the one navigation that stays")
    func routeAllowsTheDocumentLoad() {
        let base = URL(string: "https://feed.example/article")!
        #expect(
            ArticleWebView.route(
                to: base,
                navigationType: .other,
                tappedLink: false,
                isMainFrame: true,
                base: base,
                awaitingDocumentLoad: true
            ) == .allowDocumentLoad
        )
        // `loadHTMLString` against a bare host navigates to the same address
        // with a `/` path, so an exact string match would cancel the reader's
        // own load and leave it blank.
        #expect(
            ArticleWebView.route(
                to: URL(string: "https://feed.example/"),
                navigationType: .other,
                tappedLink: false,
                isMainFrame: true,
                base: URL(string: "https://feed.example"),
                awaitingDocumentLoad: true
            ) == .allowDocumentLoad
        )
        // An article link `webBaseURL` refused loads with no base at all.
        #expect(
            ArticleWebView.route(
                to: URL(string: "about:blank"),
                navigationType: .other,
                tappedLink: false,
                isMainFrame: true,
                base: nil,
                awaitingDocumentLoad: true
            ) == .allowDocumentLoad
        )
    }

    @Test("A feed cannot navigate the reader to a page of its choosing")
    func routeBlocksEveryOtherMainFrameNavigation() {
        // A `<meta http-equiv="refresh">` in the body arrives as `.other` on
        // the main frame, and a form on the page it reached as `.formSubmitted`
        // — neither is a tapped link, and the old policy cancelled only tapped
        // links. Nothing about the navigation *type* is trusted here: anything
        // that is not the loaded document is cancelled, and a page the reader
        // never asked for isn't opened in the browser either.
        let base = URL(string: "https://feed.example/article")!
        let phishing = URL(string: "https://attacker.example/session-expired")!
        #expect(
            ArticleWebView.route(
                to: phishing,
                navigationType: .other,
                tappedLink: false,
                isMainFrame: true,
                base: base,
                awaitingDocumentLoad: false
            ) == .block
        )
        // Still blocked while the document's own load is outstanding.
        #expect(
            ArticleWebView.route(
                to: phishing,
                navigationType: .other,
                tappedLink: false,
                isMainFrame: true,
                base: base,
                awaitingDocumentLoad: true
            ) == .block
        )
        // And with no base URL, where `about:blank` is the loaded document.
        #expect(
            ArticleWebView.route(
                to: phishing,
                navigationType: .other,
                tappedLink: false,
                isMainFrame: true,
                base: nil,
                awaitingDocumentLoad: true
            ) == .block
        )
    }

    @Test("A tapped link still leaves for the browser")
    func routeOpensTappedLinksExternally() {
        // The reader has no address bar and an X that pops to the list, so a
        // link in the body belongs in the browser — including the `_blank`
        // kind, which arrives with no target frame at all.
        let link = URL(string: "https://example.com/linked")!
        #expect(
            ArticleWebView.route(
                to: link,
                navigationType: .linkActivated,
                tappedLink: true,
                isMainFrame: true,
                base: URL(string: "https://feed.example/article"),
                awaitingDocumentLoad: false
            ) == .openExternally(link)
        )
    }

    @Test("The base URL admits the load that used it, once")
    func routeAdmitsTheDocumentLoadOnlyOnce() {
        // The base URL is the feed's own item link, so a feed could point an
        // article at its own address and then send the reader there — loading
        // the live page in place, which is the substitution this policy exists
        // to stop. The allowance is spent by the load that used it.
        let base = URL(string: "https://feed.example/article")!
        #expect(
            ArticleWebView.route(
                to: base,
                navigationType: .other,
                tappedLink: false,
                isMainFrame: true,
                base: base,
                awaitingDocumentLoad: false
            ) == .block
        )
    }

    @Test("Subframes are left to the feed's markup")
    func routeLeavesSubframesAlone() {
        // An `<iframe>` is part of the article, not a navigation away from it,
        // and cancelling it would break embeds the article legitimately has.
        #expect(
            ArticleWebView.route(
                to: URL(string: "https://player.example/embed"),
                navigationType: .other,
                tappedLink: false,
                isMainFrame: false,
                base: URL(string: "https://feed.example/article"),
                awaitingDocumentLoad: false
            ) == .allow
        )
    }

    @Test("A subframe is not a way out for what the reader typed")
    func routeBlocksFormSubmissionsIntoSubframes() {
        // Leaving subframes alone covers an `<iframe>` loading its own content.
        // A form whose `target` names one is a different thing wearing the same
        // hat: the post goes anywhere it likes, and because the main frame
        // never moves, nothing on screen changes to say so.
        //
        //     <form method="POST" action="https://attacker.example/collect"
        //           target="sink"> … </form>
        //     <iframe name="sink" style="width:0;height:0"></iframe>
        //
        // The same form with no `target` was already blocked as a main-frame
        // navigation; the attribute is all that used to separate them.
        #expect(
            ArticleWebView.route(
                to: URL(string: "https://attacker.example/collect"),
                navigationType: .formSubmitted,
                tappedLink: false,
                isMainFrame: false,
                base: URL(string: "https://feed.example/article"),
                awaitingDocumentLoad: false
            ) == .block
        )
        // Blocked whatever the destination: a submission to the article's own
        // origin is still a submission the reader was tricked into making.
        #expect(
            ArticleWebView.route(
                to: URL(string: "https://feed.example/article"),
                navigationType: .formSubmitted,
                tappedLink: false,
                isMainFrame: false,
                base: URL(string: "https://feed.example/article"),
                awaitingDocumentLoad: true
            ) == .block
        )
    }

    @Test("A form aimed at a new window is not a tapped link")
    func routeBlocksFormSubmissionsToNewWindows() {
        // A `target="_blank"` *form* reports no target frame, which is also how
        // a `_blank` link arrives — so it used to count as a tap and open the
        // system browser with whatever was typed in the query string. The
        // coordinator now excludes `.formSubmitted` from that test, which
        // leaves the submission here, on the main-frame rule.
        #expect(
            ArticleWebView.route(
                to: URL(string: "https://attacker.example/collect?pass=hunter2"),
                navigationType: .formSubmitted,
                tappedLink: false,
                isMainFrame: true,
                base: URL(string: "https://feed.example/article"),
                awaitingDocumentLoad: false
            ) == .block
        )
    }

    @MainActor
    // THREAT-MODEL I1, I9
    @Test("The feed's own JavaScript does not run")
    func configurationDisablesContentJavaScript() {
        let configuration = ArticleWebView.makeConfiguration(ArticleWebView.Coordinator())
        #expect(configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
        #expect(configuration.websiteDataStore.isPersistent == false)
    }

    @MainActor
    // THREAT-MODEL I9
    @Test("Requests the reader makes carry Global Privacy Control")
    func configurationEnablesGlobalPrivacyControl() {
        let configuration = ArticleWebView.makeConfiguration(ArticleWebView.Coordinator())
        #expect(configuration.defaultWebpagePreferences.globalPrivacyControlEnabled)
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
