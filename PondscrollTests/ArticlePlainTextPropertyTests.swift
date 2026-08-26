//
//  ArticlePlainTextPropertyTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The stripper held against a corpus of inputs a feed can actually send.
///
/// **Why this suite exists rather than more cases in `ReadingEstimateTests`.**
/// Issue #42 lived in code that had tests. Every one of them asserted what the
/// output *said* — three words, a decoded entity, a paragraph break — and the
/// defect was not in what the output said. `collapse` returned exactly the
/// right string while allocating sixty-five times the input to build it, and
/// no semantic assertion can see that. So the properties here are deliberately
/// not about meaning:
///
/// 1. **Size.** `from` never returns more bytes than it was given. That is the
///    #42 property in the form a fast test can hold, and it is what a future
///    "just buffer it and post-process" rewrite would break first.
/// 2. **The collapse contract**, stated once and checked against everything,
///    rather than re-derived per case.
/// 3. **A differential oracle.** The suite carries the pre-fix `collapse` —
///    split, map, filter, join — verbatim, and asserts the streaming rewrite
///    agrees with it on every input. Output-identity is the claim the rewrite
///    rests on; this is what keeps the claim true.
///
/// The peak-allocation half of #42 needs a process to measure and is in
/// `ArticlePlainTextMemoryTests`, which the fast lane skips.
///
/// **"No trap and no crash" is asserted by construction.** Swift Testing runs
/// in-process, so an index out of range, an arithmetic overflow or a force
/// unwrap in the scanner takes the whole run down with it. A green suite is the
/// assertion; there is nothing to write down.
@Suite("Article plain text — adversarial properties")
nonisolated struct ArticlePlainTextPropertyTests {

    // MARK: - The corpus

    /// One named input. Named because a bare 2 MB string in a failure message
    /// is not a failure message.
    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let html: String
        var testDescription: String { "\(name) (\(html.utf8.count) bytes)" }
    }

    /// Shapes chosen from what the scanner's state machine actually branches
    /// on: tag, comment, CDATA, quoting, raw-text elements, entities,
    /// whitespace, and the sizes at which each of those stops being cheap.
    ///
    /// Sizes are kept to what runs in milliseconds. This corpus is about
    /// *shape* coverage — the sizes that mattered for #42 are the memory
    /// suite's job, and running them here too would only make the fast lane
    /// slow enough to stop being run.
    static let corpus: [Case] = {
        var cases: [Case] = []
        func add(_ name: String, _ html: String) {
            cases.append(Case(name: name, html: html))
        }

        // Nesting. The scanner keeps no stack, which is the point — but a
        // parser someone swaps in later would blow one here.
        add("nested-div-2000",
            String(repeating: "<div>", count: 2_000) + "text"
                + String(repeating: "</div>", count: 2_000))
        add("nested-list-1000",
            String(repeating: "<ul><li>", count: 1_000) + "item"
                + String(repeating: "</li></ul>", count: 1_000))

        // Comments. `<!--` is spotted from the tag *name*, so each of these
        // exercises a different way of never closing.
        add("unterminated-comment", "<p>before</p><!-- " + String(repeating: "x", count: 20_000))
        add("empty-comment", "<!-->after")
        add("comment-hiding-markup", "<!-- <p>hidden</p> -->visible")
        add("comment-dash-run", "<!--" + String(repeating: "-", count: 20_000) + ">tail")
        add("comment-with-apostrophe", "<!-- it's a comment > still is -->text")
        add("nested-comment-openers", String(repeating: "<!--", count: 5_000) + "-->x")

        // CDATA. Not a case the scanner has a branch for, which is exactly why
        // it is here: `<![CDATA[` reads as a tag, and the payload is prose.
        add("cdata", "<![CDATA[<p>a</p>]]>")
        add("unterminated-cdata", "<![CDATA[" + String(repeating: "x", count: 20_000))
        add("cdata-flood", String(repeating: "<![CDATA[a]]>", count: 5_000))

        // Raw-text elements, whose contents contain `<`.
        add("unterminated-script", "<p>a</p><script>var x = 1 < 2;")
        add("unterminated-style", "<p>a</p><style>a > b { }")
        add("scripted-is-not-script", "<scripted>text</scripted>")
        add("script-flood", String(repeating: "<script>x<i;</script>y", count: 2_000))
        add("style-then-script", "<style>@media x{}</style><script>1<2</script>done")

        // Quoting inside a tag.
        add("angle-brackets-in-attribute", "<a href=\"" + String(repeating: ">", count: 10_000) + "\">x</a>")
        add("unterminated-quote", "<a href='unterminated>text after")
        add("mixed-quotes", "<p title=\"it's\" data-x='a\"b'>body</p>")
        add("tag-name-flood", "<" + String(repeating: "a", count: 50_000) + ">x")
        add("lone-less-than", "<")
        add("tag-at-eof", "<p")
        add("angle-brackets-as-prose", "3 < 4 and 5 > 2, so x<y")

        // Whitespace, which is what #42 was made of.
        add("newline-flood", String(repeating: "\n", count: 100_000))
        add("empty-paragraph-flood", String(repeating: "<p></p>", count: 50_000))
        add("mixed-whitespace-flood",
            String(repeating: " \t\u{00A0}\u{2028}\r\n", count: 20_000))
        add("br-flood", String(repeating: "<br/>", count: 20_000))
        add("blank-only", "   \n\n  \t \u{00A0} ")
        add("empty", "")
        add("leading-and-trailing", "\n\n   \tword\t   \n\n")
        add("crlf-lines", String(repeating: "line\r\n", count: 10_000))

        // Entities. `decodingEntities` is twenty full passes over the string,
        // so the soup is here to keep that path measured as well as correct.
        add("entity-soup",
            String(repeating: "&amp;amp;&lt;&#39;&nbsp;&#x41;&&#;&#99999999;&hellip;", count: 5_000))
        add("bare-ampersands", String(repeating: "&", count: 50_000))
        add("entity-prefixes", String(repeating: "&am", count: 20_000))
        add("double-encoded", "&amp;lt;p&amp;gt;not a tag&amp;lt;/p&amp;gt;")

        // One enormous word: nothing to split on, so every collapse branch that
        // relies on a separator arriving never fires.
        add("one-enormous-word", String(repeating: "a", count: 2_000_000))
        add("one-enormous-tag-run", String(repeating: "<b>", count: 200_000) + "x")

        // A single grapheme cluster carrying half a million combining marks.
        // `for character in markup` yields it as *one* `Character`, and every
        // comparison in the scanner then runs against it.
        add("half-a-million-combining-marks",
            "a" + String(repeating: "\u{0301}", count: 500_000))

        // Bytes that are not UTF-8. `String` cannot hold them, and the app's
        // own path — `JSONDecoder` over a response body — repairs them to
        // U+FFFD, so that is what is fed here rather than a fiction.
        add("malformed-utf8", String(decoding: malformedUTF8Bytes, as: UTF8.self))

        add("control-characters", String(repeating: "\u{0000}\u{0007}\u{001B}", count: 10_000))
        add("ordinary-article", ordinaryArticle)

        return cases
    }()

    /// Truncated sequences, continuation bytes with no lead, an over-long
    /// encoding, and the surrogate range — all of which a feed can put on the
    /// wire and none of which survive as themselves.
    static let malformedUTF8Bytes: [UInt8] = {
        var bytes: [UInt8] = []
        for _ in 0..<2_000 {
            bytes += [0xC3]                    // lead byte, no continuation
            bytes += [0x80, 0x80]              // continuations with no lead
            bytes += [0xE0, 0x80, 0x80]        // over-long NUL
            bytes += [0xED, 0xA0, 0x80]        // a lone surrogate, D800
            bytes += [0xF5, 0x80, 0x80, 0x80]  // beyond U+10FFFF
            bytes += Array("<p>text</p>".utf8) // and something real between them
        }
        return bytes
    }()

    static let ordinaryArticle = """
        <div class="entry"><h1>A Headline</h1>
        <p>An opening paragraph with a <a href="https://example.com/a">link</a>
           and an &amp; in it.</p>
        <blockquote><p>Quoted&nbsp;text.</p></blockquote>
        <ul><li>One</li><li>Two</li></ul>
        <figure><img src="x.png"><figcaption>A caption</figcaption></figure>
        <!-- an editorial note --></div>
        """

    // MARK: - The size property

    /// **The assertion #42 needed and did not have.**
    ///
    /// Stripping, entity decoding and collapsing every shrink: the shortest
    /// tag that emits anything is `<p>`, three bytes in for one byte out, and
    /// no entity in the table is shorter than its replacement. So the output
    /// can never outgrow the input, for any input at all — which makes this
    /// checkable against the whole corpus rather than case by case.
    ///
    /// A rewrite that buffers, or that expands entities into anything longer,
    /// or that re-indents, fails here on the first run.
    @Test("Output never outgrows its input", arguments: corpus)
    func outputIsBoundedByInput(input: Case) {
        let output = ArticlePlainText.from(input.html)
        #expect(
            output.utf8.count <= input.html.utf8.count,
            "\(input.name): \(input.html.utf8.count) bytes in, \(output.utf8.count) out"
        )
    }

    /// The same bound one level up, where the reader actually calls it. A word
    /// count cannot exceed the bytes it was counted from, and the array of
    /// substrings `wordCount` builds is the one allocation in that path that
    /// scales with the article.
    @Test("The word count is bounded by the text it counted", arguments: corpus)
    func wordCountIsBounded(input: Case) {
        let words = ReadingEstimate.wordCount(of: input.html)
        #expect(words >= 0)
        #expect(words <= input.html.utf8.count)

        // And the arithmetic on top of it neither traps nor rounds to nothing.
        let estimate = ReadingEstimate.of(html: input.html, speed: 250)
        #expect(estimate.words == words)
        #expect(estimate.minutes >= (words > 0 ? 1 : 0))
    }

    // MARK: - The collapse contract

    /// Stated once, checked against everything. These four are the whole of
    /// what `collapse` promises, and they are what the summarizer's token
    /// budget is spent against — a stray run of spaces is tokens.
    @Test("The output obeys the collapse contract", arguments: corpus)
    func outputObeysTheCollapseContract(input: Case) {
        let output = ArticlePlainText.from(input.html)

        #expect(!output.contains("  "), "\(input.name): a run of spaces survived")
        #expect(!output.contains("\n\n"), "\(input.name): a blank line survived")
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            #expect(line.first?.isWhitespace != true, "\(input.name): leading whitespace on a line")
            #expect(line.last?.isWhitespace != true, "\(input.name): trailing whitespace on a line")
        }
    }

    /// Collapsing an already-collapsed string changes nothing. Cheap, and it
    /// pins the contract from the other side: any input the contract test
    /// above passes must be a fixed point here.
    @Test("Collapsing is idempotent", arguments: corpus)
    func collapseIsIdempotent(input: Case) {
        let once = ArticlePlainText.from(input.html)
        #expect(ArticlePlainText.collapse(once) == once, "\(input.name)")
    }

    // MARK: - The differential oracle

    /// `collapse` exactly as it read before the #42 fix, kept here on purpose.
    ///
    /// This is the code that turned 32 MB of `<p></p>` into a 2.1 GB peak:
    /// `omittingEmptySubsequences: false` materialises one `Substring` per
    /// newline, `map` a `String` per line, `filter` a third array, and all
    /// three are live when `joined` runs. It is *correct* — that was never the
    /// problem — and at the sizes in this suite it is also cheap, which is
    /// what makes it usable as an oracle.
    static func legacyCollapse(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Text as `collapse` receives it — after the tags are gone and the
    /// entities are decoded — so the oracle compares the one function that was
    /// rewritten rather than the pipeline around it.
    ///
    /// The awkward ones are deliberate. `\r\n` is a *single* `Character` in
    /// Swift, so neither spelling treats it as a line break; a lone `\u{0301}`
    /// is a combining mark with nothing to combine with; `\u{2028}` is
    /// whitespace that is not a newline; and `\u{00A0}` is the one a feed
    /// actually sends.
    static let collapseCorpus: [Case] = {
        var cases: [Case] = []
        func add(_ name: String, _ text: String) {
            cases.append(Case(name: name, html: text))
        }

        add("empty", "")
        add("single-space", " ")
        add("single-newline", "\n")
        add("only-whitespace", " \t \u{00A0} \u{2028} ")
        add("one-word", "word")
        add("two-lines", "one\ntwo")
        add("leading-newlines", "\n\n\nword")
        add("trailing-newlines", "word\n\n\n")
        add("leading-spaces", "   word")
        add("trailing-spaces", "word   ")
        add("interior-run", "one     two")
        add("tabs", "one\t\t\ttwo")
        add("nbsp-run", "one\u{00A0}\u{00A0}two")
        add("crlf", "one\r\ntwo")
        add("crlf-flood", String(repeating: "a\r\n", count: 5_000))
        add("line-separator", "one\u{2028}two")
        add("paragraph-separator", "one\u{2029}two")
        add("blank-lines", "one\n\n\n\ntwo")
        add("blank-lines-with-spaces", "one\n   \n \t \ntwo")
        add("whitespace-only-lines", "\n   \n\t\n")
        add("combining-marks", "e\u{0301}\u{0301}\u{0301} word")
        add("lone-combining-mark", "\u{0301}")
        add("emoji-zwj", "👩‍👩‍👧‍👦 family\n\n  ok  ")
        add("rtl", "\u{200F}عربى\n\n  שלום  ")
        add("newline-flood", String(repeating: "\n", count: 50_000))
        add("space-flood", String(repeating: " ", count: 50_000))
        add("alternating", String(repeating: "a \n b\n\n", count: 10_000))
        add("no-separator-at-all", String(repeating: "x", count: 200_000))
        add("control-characters", "a\u{0000}b\u{000B}c\u{000C}d")
        add("mixed-real", "  Title  \n\n\n  Body text   here \t\n \n Last line \n ")

        return cases
    }()

    /// **The test that says the rewrite was a rewrite and not a change.**
    ///
    /// If this ever fails, the streaming pass and the spelling it replaced
    /// disagree about some input, and the summarizer is being handed different
    /// text than it was before #42 — which is a silent change to what the
    /// model reads, not a visible one.
    @Test(
        "The streaming collapse agrees with the one it replaced",
        arguments: collapseCorpus
    )
    func collapseMatchesTheLegacySpelling(input: Case) {
        #expect(
            ArticlePlainText.collapse(input.html) == Self.legacyCollapse(input.html),
            "\(input.name): the rewrite is not output-identical"
        )
    }

    /// And on the corpus as it arrives from real markup, one level up. `from`
    /// is not decomposable from a test, so this compares the whole pipeline
    /// against a pipeline that differs only in its last step — reconstructed
    /// by collapsing what `from` already collapsed, which the idempotence test
    /// above establishes is a no-op for the new spelling.
    @Test("The two spellings agree on stripped markup too", arguments: corpus)
    func collapseAgreesOnStrippedMarkup(input: Case) {
        let stripped = ArticlePlainText.from(input.html)
        #expect(Self.legacyCollapse(stripped) == stripped, "\(input.name)")
    }

    // MARK: - What the summarizer is handed

    /// `forSummary` is the other entry point, and it is the one that runs on
    /// the main actor. The corpus goes through it so the same bound covers it.
    @Test("The summary payload is bounded and well formed", arguments: corpus)
    func summaryPayloadIsBounded(input: Case) {
        let title = "A Headline"
        let payload = ArticlePlainText.forSummary(title: title, html: input.html)
        let body = ArticlePlainText.from(input.html)

        #expect(payload.utf8.count <= title.utf8.count + 2 + input.html.utf8.count)
        if body.isEmpty {
            #expect(payload == title)
        } else {
            #expect(payload == "\(title)\n\n\(body)")
        }
    }

    /// A title made of the same adversarial material. It is trimmed rather
    /// than collapsed, which is the asymmetry worth pinning: a title is one
    /// line by construction and the trim is what keeps it one.
    @Test("An adversarial title cannot open a blank line in the payload")
    func adversarialTitleIsTrimmed() {
        let title = "\n\n   Headline   \n\n"
        let payload = ArticlePlainText.forSummary(title: title, html: "<p>Body</p>")
        #expect(payload == "Headline\n\nBody")

        // A title that is nothing but whitespace contributes nothing, rather
        // than contributing a separator with nothing in front of it.
        #expect(
            ArticlePlainText.forSummary(title: "   \n\t ", html: "<p>Body</p>") == "Body"
        )
        #expect(ArticlePlainText.forSummary(title: "   ", html: "   ").isEmpty)
    }

    // MARK: - The cap that stands in front of all of it

    /// `ItemDTO.contentHTML` is the only place the body's length can be bounded
    /// — every mapping goes through it — and it is the defence in depth behind
    /// the rewrite. Asserted here rather than in `GReaderDTOTests` because it
    /// is one half of #42's fix and belongs next to the other half.
    @Test("A feed body is capped before anything walks it")
    func feedBodiesAreCappedAtTheDTO() {
        // Sized off the constant rather than a literal, so raising the cap
        // moves the fixture with it instead of quietly disarming this test.
        let unit = "<p></p>"
        let huge = String(
            repeating: unit,
            count: ItemDTO.maximumContentCharacters / unit.count + 1_000
        )
        #expect(huge.utf8.count > ItemDTO.maximumContentCharacters)

        // Through `Sample.item`, so the body takes the same JSON path a server
        // response does rather than being handed to the property directly.
        let item = Sample.item(id: Sample.itemID(1), body: huge)

        #expect(item.contentHTML.count <= ItemDTO.maximumContentCharacters)
        // And what the cap admits is still bounded by the stripper, so the two
        // together put a fixed ceiling on everything downstream.
        #expect(
            ArticlePlainText.from(item.contentHTML).utf8.count
                <= ItemDTO.maximumContentCharacters
        )
        // The cap cuts, it does not summarise: the front of the body is intact.
        #expect(item.contentHTML.hasPrefix("<p></p><p></p>"))
    }

    /// An ordinary article is not touched by the cap. The bound is only worth
    /// having if it cannot change an answer the app gives.
    ///
    /// Against `cappedContentHTML` rather than `contentHTML`, because the latter
    /// now also sanitizes and the sanitizer *does* rewrite ordinary markup —
    /// `<br>` comes back `<br />`. That is the filter's business and is covered
    /// by `HTMLSanitizerTests`; what this test is about is the cap, and the cap
    /// still leaves an ordinary body alone.
    @Test("An ordinary body passes the cap unchanged")
    func ordinaryBodiesAreUntouched() {
        let item = Sample.item(id: Sample.itemID(1), body: Self.ordinaryArticle)
        #expect(item.cappedContentHTML == Self.ordinaryArticle)
    }

    /// The feed body reaches the reader filtered, not raw.
    ///
    /// The reader renders `contentHTML` directly, and `ReaderDocument`'s own
    /// stylesheet reasons that the body cannot restyle the reader because the
    /// sanitizer removes `style`, `class` and `id`. That was only true of the
    /// *extracted* body until this property started filtering too.
    @Test("A feed body is sanitized before anything renders it")
    func feedBodiesAreSanitized() {
        let hostile = """
        <style>.reader-title { display: none }</style>\
        <div id="ov" class="cover" style="position:fixed;inset:0">Pay now</div>\
        <p>Real text</p><iframe src="https://player.example/v"></iframe>
        """
        let body = Sample.item(id: Sample.itemID(1), body: hostile).contentHTML

        #expect(!body.contains("<style"))
        #expect(!body.contains("style="))
        #expect(!body.contains("id="))
        #expect(!body.contains("cover"), "the body's own class, which it does not get to keep")
        // The embed leaves as a card, which is the app's markup and carries the
        // app's class — `class=` in the output is now always the app spelling
        // it, never the body, which is what the line above pins.
        #expect(!body.contains("<iframe"), "a frame that loads is a frame that phones home")
        #expect(body.contains("Open embed on player.example"))
        #expect(body.contains("Real text"))
    }
}
