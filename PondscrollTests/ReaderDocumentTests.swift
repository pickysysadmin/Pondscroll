//
//  ReaderDocumentTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The reader's CSS, which is the one part of Pane 3 a unit test can reach —
/// a `WKWebView` renders the result and nothing here can assert on pixels.
@Suite("Reader document")
struct ReaderDocumentTests {

    private func header(
        title: String = "A Headline",
        dateLine: String = "1 January 2026 at 9:00 AM",
        byline: String = "Ada Lovelace · Example Feed",
        url: URL? = URL(string: "https://example.com/a"),
        stats: String = ""
    ) -> ReaderDocument.Header {
        ReaderDocument.Header(title: title, dateLine: dateLine, byline: byline, url: url, stats: stats)
    }

    private func html(
        header: ReaderDocument.Header? = nil,
        body: String = "<p>Hello</p>",
        size: Double = 17,
        family: AppFontFamily = .system,
        isDark: Bool = false
    ) -> String {
        ReaderDocument.html(
            header: header ?? self.header(),
            body: body,
            typography: ReaderTypography(fontSize: size, family: family),
            isDark: isDark
        )
    }

    /// Every `--reader-*` name the string sets.
    private func customProperties(in text: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: "--reader-[a-z-]+")
        let range = NSRange(text.startIndex..., in: text)
        let names = pattern.matches(in: text, range: range).compactMap { match -> String? in
            Range(match.range, in: text).map { String(text[$0]) }
        }
        return Set(names)
    }

    @Test("Feed HTML is injected as markup, not escaped into text")
    func bodyIsInjectedRaw() {
        // Escaping it would render every article as its own source.
        let document = html(body: "<figure><img src=\"a.png\"></figure>")
        #expect(document.contains("<figure><img src=\"a.png\"></figure>"))
    }

    @Test("Font size lands as whole pixels")
    func fontSizeIsWholePixels() {
        #expect(html(size: 21.4).contains("--reader-font-size: 21px;"))
    }

    @Test("Each family writes its own stack")
    func familyWritesItsStack() {
        for family in AppFontFamily.allCases {
            #expect(html(family: family).contains("--reader-font-family: \(family.cssStack);"))
        }
    }

    @Test("Light and dark documents carry the matching palette")
    func themeColorsFollowTheAppearance() {
        #expect(html(isDark: false).contains(ReaderDocument.Theme.light.background))
        #expect(html(isDark: false).contains("color-scheme: light"))
        #expect(html(isDark: true).contains(ReaderDocument.Theme.dark.background))
        #expect(html(isDark: true).contains("color-scheme: dark"))
        #expect(ReaderDocument.Theme.light != ReaderDocument.Theme.dark)
    }

    @Test("The restyle script sets exactly what the document sets")
    func scriptAndDocumentAgree() {
        // If these drift, a font change silently stops applying to whichever
        // property the script forgot — and only in an already-loaded article,
        // which is the hardest case to notice.
        let document = html()
        let script = ReaderDocument.styleScript(typography: .default, isDark: false)

        #expect(customProperties(in: script) == customProperties(in: document))
    }

    @Test("The script restyles in place rather than reloading")
    func scriptTargetsTheRootElement() {
        let script = ReaderDocument.styleScript(
            typography: ReaderTypography(fontSize: 24, family: .serif),
            isDark: true
        )
        #expect(script.contains("document.documentElement.style.setProperty"))
        #expect(script.contains("'24px'"))
        #expect(script.contains(ReaderDocument.Theme.dark.foreground))
        #expect(!script.contains("location.reload"))
    }

    @Test("No font stack can break out of the script's string literal")
    func familyStacksAreQuoteFree() {
        // The stacks are interpolated into a JavaScript single-quoted string.
        // A quote or a backslash in one would end the literal early.
        for family in AppFontFamily.allCases {
            #expect(!family.cssStack.contains("'"))
            #expect(!family.cssStack.contains("\""))
            #expect(!family.cssStack.contains("\\"))
        }
    }

    // MARK: - Header

    @Test("The title block is in the document, so it scrolls with the body")
    func headerIsPartOfTheDocument() {
        // The whole point of Pane 3's header living here rather than in
        // SwiftUI: nothing has to track scroll offset to hide it.
        let document = html()
        #expect(document.contains("<header class=\"reader-header\">"))
        #expect(document.contains("<h1 class=\"reader-title\">"))
        #expect(document.contains("A Headline"))
        #expect(document.contains("1 January 2026 at 9:00 AM"))
        #expect(document.contains("Ada Lovelace · Example Feed"))
        // Before the body, or it isn't a header.
        let headerIndex = document.range(of: "reader-header")?.lowerBound
        let bodyIndex = document.range(of: "<p>Hello</p>")?.lowerBound
        #expect(headerIndex != nil && bodyIndex != nil && headerIndex! < bodyIndex!)
    }

    @Test("The headline links to the original article")
    func headlineIsALink() {
        // This is what replaced the SwiftUI `Button` — `ArticleWebView` opens
        // `.linkActivated` externally, so the link is the whole mechanism.
        let document = html(header: header(url: URL(string: "https://example.com/a")))
        #expect(document.contains("<a href=\"https://example.com/a\">A Headline"))
        #expect(document.contains("class=\"reader-link\""))
    }

    @Test("A feed item with no link is drawn as words, not a dead link")
    func headlineWithoutURLIsPlain() {
        // The element, not the bare class name — every one of these also
        // appears in the stylesheet above the body.
        let document = html(header: header(url: nil))
        #expect(document.contains("<h1 class=\"reader-title\">A Headline<a class=\"reader-copy\""))
        #expect(!document.contains("<span class=\"reader-link\""))
        #expect(!document.contains("<a href="))
    }

    // THREAT-MODEL I6
    @Test("A non-web item link is drawn as words rather than a dead link")
    func headlineWithNonWebURLIsPlain() {
        // `decodeLenientURL` puts any scheme on `Article.url`, and the opener
        // refuses everything but http/https — so drawing this as a link would
        // promise a tap that does nothing.
        for candidate in ["file:///Applications/", "shortcuts://run-shortcut?name=x"] {
            let document = html(header: header(url: URL(string: candidate)))
            #expect(document.contains("<h1 class=\"reader-title\">A Headline<a class=\"reader-copy\""))
            #expect(!document.contains("<a href="))
        }
    }

    @Test("The headline carries a copy link, outside the link to the article")
    func headlineHasACopyLink() {
        // Outside, or a tap on the glyph would be a tap on the headline and
        // leave for the browser instead of copying.
        let document = html(header: header(url: URL(string: "https://example.com/a")))
        let copyLink = "<a class=\"reader-copy\" href=\"\(ReaderDocument.copyTitleURL.absoluteString)\""
        #expect(document.contains("</span></a>" + copyLink))
        #expect(document.contains("aria-label=\"Copy title\""))
        // The copy link routes on its URL; if it drifts, taps open nothing.
        #expect(
            ArticleWebView.policy(
                navigationType: .linkActivated,
                targetFrame: .main,
                to: ReaderDocument.copyTitleURL,
                base: URL(string: "https://example.com/a"),
                awaitingDocumentLoad: false
            ) == .copyTitle
        )
    }

    @Test("An untitled article has nothing to copy")
    func untitledHasNoCopyLink() {
        let document = html(header: header(title: ""))
        #expect(!document.contains("<a class=\"reader-copy\""))
    }

    @Test("The copied script toggles the class the copy link carries")
    func copiedScriptMatchesTheLink() {
        #expect(ReaderDocument.copiedScript.contains(".\(ReaderDocument.copyTitleClass)'"))
        #expect(html().contains("<a class=\"\(ReaderDocument.copyTitleClass)\""))
    }

    @Test("An empty title is drawn as Untitled")
    func emptyTitleFallsBack() {
        // Otherwise the headline is a tappable strip of nothing.
        #expect(html(header: header(title: "")).contains("Untitled"))
    }

    @Test("An absent date is left out, and an empty byline is drawn hidden rather than blank")
    func emptyFieldsAreOmitted() {
        // Plenty of feeds supply neither an author nor a usable date. The
        // byline's line stays in the document, hidden, because the stats can
        // arrive after it has loaded and `statsScript` needs it to write to.
        let document = html(header: header(dateLine: "", byline: ""))
        #expect(!document.contains("<p class=\"reader-date\">"))
        #expect(document.contains("<p class=\"reader-byline\" hidden>"))
        #expect(document.contains("<h1 class=\"reader-title\">"))
    }

    @Test("The stats follow the byline, with a separator only when both are there")
    func statsJoinTheByline() {
        let both = html(header: header(byline: "Ada", stats: "120 words · 1 min read"))
        #expect(both.contains("<p class=\"reader-byline\">"))
        #expect(both.contains("<span class=\"reader-author\">Ada</span>"))
        #expect(both.contains("<span class=\"reader-stats-separator\"> · </span>"))
        #expect(both.contains("<span class=\"reader-stats\">120 words · 1 min read</span>"))

        // No author: the stats alone, and no dangling separator.
        let statsOnly = html(header: header(byline: "", stats: "9 words · 1 min read"))
        #expect(statsOnly.contains("<p class=\"reader-byline\">"))
        #expect(statsOnly.contains("<span class=\"reader-stats-separator\" hidden> · </span>"))
    }

    @Test("The stats are not part of the header's identity, so a new count doesn't reload")
    func statsAreNotPartOfTheIdentity() {
        // The words in a comic's images are counted after the document has
        // loaded (#118). A reload for that would re-request every image.
        #expect(header(stats: "8 words · 1 min read").identity
            == header(stats: "120 words · 1 min read").identity)
    }

    @Test("The stats script carries its text as a string literal, whatever it holds")
    func statsScriptEncodesItsText() {
        let script = ReaderDocument.statsScript(stats: "it's \"quoted\" </script>")
        #expect(script.contains(#"var text = "it's \"quoted\" <\/script>";"#))
        #expect(script.contains(".reader-header .reader-byline"))
    }

    // THREAT-MODEL I8
    @Test("Header text is escaped, unlike the body")
    func headerTextIsEscaped() {
        // The one rule that makes this file's two inputs different: `body` is
        // markup and `Header` is plain text. A title carrying `<` would
        // otherwise break the document, or inject markup into it.
        let document = html(
            header: header(
                title: "Fish <script>alert(1)</script> & Chips",
                dateLine: "",
                byline: "\"Quoted\" <b>Feed</b>"
            )
        )
        #expect(!document.contains("<script>alert(1)</script>"))
        #expect(document.contains("Fish &lt;script&gt;alert(1)&lt;/script&gt; &amp; Chips"))
        #expect(document.contains("&quot;Quoted&quot; &lt;b&gt;Feed&lt;/b&gt;"))
    }

    @Test("An ampersand in the article's URL survives as one entity, not two")
    func urlIsEscapedOnce() {
        // `&` has to be replaced before the other four, or it goes on to mangle
        // the entities they introduce — `&amp;amp;`.
        let document = html(header: header(url: URL(string: "https://example.com/a?x=1&y=2")))
        #expect(document.contains("href=\"https://example.com/a?x=1&amp;y=2\""))
        #expect(!document.contains("&amp;amp;"))
    }

    @Test("A header change is a different document, so it can reach the screen")
    func headerIdentityTracksItsFields() {
        // The header is baked into the document and can only be updated by a
        // reload. The feed's title resolves after the reader opens, so a byline
        // change has to count as a new document.
        #expect(header().identity == header().identity)
        #expect(header().identity != header(byline: "Unknown feed").identity)
        #expect(header().identity != header(title: "Another").identity)
        #expect(header().identity != header(dateLine: "2 January 2026").identity)
        #expect(header().identity != header(url: nil).identity)
    }

    @Test("The title block scales with the reader's own text size")
    func headerScalesWithTypography() {
        // In `em` against `--reader-font-size`, so the text-size control moves
        // the headline too. As native SwiftUI it never did.
        let document = html()
        #expect(document.contains(".reader-title { margin: 0.25em 0 0.35em; font-size: 1.65em"))
    }

    @Test("Images and tables are constrained to the viewport")
    func mediaIsConstrained() {
        // A feed body full of 2000px images scrolls sideways otherwise, which
        // on iPhone is indistinguishable from a broken layout.
        let document = html()
        #expect(document.contains("max-width: 100%"))
        #expect(document.contains("width=device-width"))
    }

    @Test("The document styles the card the sanitizer leaves for an embed")
    func embedPlaceholderIsStyled() {
        // `EmbedPlaceholder` writes the markup and this file draws it; the two
        // meet at the class names and nowhere else, so a rename on either side
        // is an unstyled card in the middle of an article and no error
        // anywhere. These are the names, asserted from the side that paints.
        let document = html(
            body: EmbedPlaceholder.markup(
                href: "https://www.youtube.com/embed/abc123",
                resolved: "https://www.youtube.com/embed/abc123"
            ) ?? ""
        )
        for name in [".reader-embed", ".reader-embed-glyph", ".reader-embed-arrow"] {
            #expect(document.contains("\(name) {"), "\(name) is written but never drawn")
        }
        #expect(document.contains("class=\"reader-embed\""), "and the body carries the card")
        // The bare `a` rule tints every link with the accent. The card is a
        // card, so it takes the body's own colour back and drops the underline.
        #expect(document.contains("text-decoration: none;"))
    }

    // MARK: - Reading progress

    @Test("The progress script posts to the handler the web view registers")
    func progressScriptUsesTheRegisteredHandlerName() {
        // Thin, but it is the assertion that survives a rename. A name that
        // disagrees with `add(_:name:)` makes `messageHandlers.<name>`
        // undefined: the JavaScript throws into a console nobody is watching
        // and Swift sees silence, so the meter simply never moves and nothing
        // anywhere reports a failure.
        #expect(ReaderDocument.progressScript.contains(
            "window.webkit.messageHandlers.\(ReaderDocument.progressHandler).postMessage"
        ))
    }

    @Test("The progress script throttles, watches for reflow, and clamps")
    func progressScriptGuardsTheThreeWaysItGoesWrong() {
        let script = ReaderDocument.progressScript
        // One message per frame, not one per scroll event — each one crosses
        // into Swift and touches an `@Observable` a view is reading.
        #expect(script.contains("requestAnimationFrame"))
        // `scrollHeight` moves without a scroll event: images finish loading,
        // and a font-size change reflows the whole article.
        #expect(script.contains("ResizeObserver"))
        // Rubber-banding overshoots both ends, and both clamp into 0…1. An
        // overshoot at the top that escaped as a negative hid the meter on
        // every pull, which resized the web view and snapped it back to the
        // top, frame after frame (#115).
        // The sentinel is only for a document shorter than the viewport. It
        // cannot be 0 or 1; both are positions a reader can genuinely be at.
        #expect(script.contains(
            "span > 0 ? Math.max(0, Math.min(1, window.scrollY / span)) : -1"
        ))
        #expect(!script.contains("Math.max(-1"))
    }

    // MARK: - Restoring a position

    /// The other half of the same name problem: `ArticleWebView` calls this
    /// function on `window` after the document loads, and a name that drifts is
    /// `undefined` at the call site and silence in Swift.
    @Test("The restore call and the script agree on the function name")
    func restoreScriptCallsTheFunctionTheScriptDefines() {
        #expect(ReaderDocument.progressScript.contains(
            "window.\(ReaderDocument.restoreFunction) = function"
        ))
        #expect(ReaderDocument.restoreScript(progress: 0.5).contains(
            "window.\(ReaderDocument.restoreFunction)(0.5)"
        ))
        // Guarded, because the call is evaluated against whatever document
        // finished loading — including one whose user script never ran.
        #expect(ReaderDocument.restoreScript(progress: 0.5).hasPrefix(
            "window.\(ReaderDocument.restoreFunction) && "
        ))
    }

    @Test("The restore call clamps the fraction it is given")
    func restoreScriptClamps() {
        #expect(ReaderDocument.restoreScript(progress: 4).contains("(1.0)"))
        #expect(ReaderDocument.restoreScript(progress: -2).contains("(0.0)"))
    }

    @Test("The restore keeps re-applying, ends itself, and yields to a gesture")
    func restoreScriptSurvivesLateLayout() {
        let script = ReaderDocument.progressScript
        // `scrollHeight` is still growing when the document finishes loading —
        // images arrive afterwards — so a single scroll lands short. The
        // `ResizeObserver` tick re-applies the target as the document settles.
        #expect(script.contains("if (target !== null) { restore(); }"))
        // Reports are suppressed while a restore is pending, so a restore that
        // never ended would freeze the meter and leave the flush nothing to
        // save. The timeout is what guarantees it ends.
        #expect(script.contains("setTimeout(finish, \(Int(ReaderDocument.restoreWindow * 1000)))"))
        // Correcting the landing by hand is exactly when a scroll the app
        // performs next would be worst.
        #expect(script.contains("'wheel', 'touchstart', 'pointerdown', 'keydown'"))
    }

    // MARK: - Holding a place across a resize (#104)

    @Test("A change of width puts the reader back where they were, for a while, and yields to a gesture")
    func progressScriptHoldsThePlaceAcrossAResize() {
        let script = ReaderDocument.progressScript
        // Anchored on whatever is at the top of the viewport, which is what
        // the reader is reading, not on a fraction of the document.
        #expect(script.contains("document.elementFromPoint(layoutWidth() / 2, y)"))
        // Captured only at the width it was measured at. Once a tick sees the
        // new width WebKit may already have moved the offset, so recapturing
        // then would record the wrong place.
        #expect(script.contains("if (place !== null && (holding || width !== place.width))"))
        // The width the text wraps to. A rotation reflows the document a frame
        // before `innerWidth` changes, and a capture in that frame restored
        // the turn to the wrong place (#112).
        #expect(script.contains("return document.documentElement.clientWidth;"))
        #expect(script.contains("var width = layoutWidth();"))
        #expect(!script.contains("innerWidth"))
        // Put back with an absolute scroll worked out from layout. A relative
        // one was re-applied before the last had landed, and cycled around
        // the target for the whole hold (#112).
        #expect(script.contains("for (var n = node; n; n = n.offsetParent) { top += n.offsetTop; }"))
        #expect(script.contains("window.scrollTo(0, y);"))
        #expect(!script.contains("scrollBy"))
        // Held, then let go, so the reader can scroll on from there.
        #expect(script.contains("holding = false; schedule(); }, \(Int(ReaderDocument.placeHoldWindow * 1000)));"))
        // A finger on the glass ends the hold as well as a restore.
        #expect(script.contains("window.addEventListener(name, release,"))
        // A restore owns the offset while it runs. Holding a place at the same
        // time would have two scrolls fighting.
        #expect(script.contains("if (target !== null) { restore(); } else { keepPlace(); }"))
    }
}
