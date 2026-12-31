//
//  SummarizationTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import FoundationModels
@testable import Pondscroll

/// The length pre-check's arithmetic and its threshold.
///
/// This is the part of Chunk 9 that decides whether a control is usable, so it
/// is pinned at the boundary rather than in the middle.
@Suite("Summary budget")
struct SummaryBudgetTests {

    @Test("The budget is the window less the reserve")
    func budgetSubtractsTheReserve() {
        #expect(SummaryBudget.inputBudget(contextSize: 4_096) == 4_096 - SummaryBudget.reservedTokens)
        // What a wider model on a later OS produces, with nothing edited: the
        // window is read from `SystemLanguageModel.contextSize`.
        #expect(SummaryBudget.inputBudget(contextSize: 16_384) == 16_384 - SummaryBudget.reservedTokens)
    }

    @Test("A window smaller than the reserve leaves nothing rather than a negative budget")
    func budgetNeverGoesNegative() {
        #expect(SummaryBudget.inputBudget(contextSize: 128) == 0)
    }

    @Test("The threshold includes the boundary")
    func boundaryFits() {
        let budget = SummaryBudget.inputBudget(contextSize: 4_096)
        #expect(SummaryLengthCheck(tokens: budget, budget: budget, isExact: true).fits)
        #expect(!SummaryLengthCheck(tokens: budget + 1, budget: budget, isExact: true).fits)
    }

    /// Only reachable when `tokenCount(for:)` throws. It rounds up so a text
    /// landing between two tokens is treated as the larger — the direction that
    /// refuses an article rather than failing mid-generation.
    @Test("The fallback estimate rounds up")
    func estimateRoundsUp() {
        #expect(SummaryBudget.estimatedTokens(in: "") == 0)
        #expect(SummaryBudget.estimatedTokens(in: "abcd") == 1)
        #expect(SummaryBudget.estimatedTokens(in: "abcde") == 2)
        #expect(SummaryBudget.estimatedTokens(in: String(repeating: "x", count: 4_000)) == 1_000)
    }
}

/// Availability, and the wording each reason gets.
@Suite("Summary availability")
struct SummaryAvailabilityTests {

    @Test("Every framework reason maps to one of ours")
    func mapsEveryReason() {
        typealias Model = SystemLanguageModel.Availability
        #expect(SummaryAvailability(Model.available) == .available)
        #expect(SummaryAvailability(Model.unavailable(.deviceNotEligible)) == .deviceNotEligible)
        #expect(
            SummaryAvailability(Model.unavailable(.appleIntelligenceNotEnabled))
                == .appleIntelligenceNotEnabled
        )
        #expect(SummaryAvailability(Model.unavailable(.modelNotReady)) == .modelNotReady)
    }

    @Test("Only the available case has no message")
    func messagesExistForEveryUnavailableReason() {
        #expect(SummaryAvailability.available.message == nil)
        #expect(SummaryAvailability.available.isAvailable)
        for reason: SummaryAvailability in [
            .deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady, .unknown,
        ] {
            #expect(!reason.isAvailable)
            #expect(reason.message?.isEmpty == false)
        }
    }

    /// The three reasons are distinguished in what the user is told, which is
    /// what the plan asks for — "not eligible" and "not switched on" are
    /// different problems with different fixes.
    @Test("The reasons say different things")
    func reasonsAreDistinguished() {
        let messages = Set(
            [
                SummaryAvailability.deviceNotEligible,
                .appleIntelligenceNotEnabled,
                .modelNotReady,
            ].compactMap(\.message)
        )
        #expect(messages.count == 3)
    }
}

/// Turning the framework's errors into the ones the reader can say.
@Suite("Summary error mapping")
struct SummarizationErrorTests {

    /// The backstop the plan asks for, caught regardless of what the pre-check
    /// decided — an estimate can be wrong, and the model's own accounting of
    /// prompt scaffolding needn't match the sum of two token counts.
    @Test("A blown context window becomes 'too long'")
    func contextWindowMapsToTooLong() {
        let error = LanguageModelError.contextSizeExceeded(
            .init(contextSize: 4_096, tokenCount: 5_000, debugDescription: "too big")
        )
        #expect(ArticleSummarizer.mapped(error) == .articleTooLong)
    }

    /// Its own case because it isn't a malfunction. A security feed carries
    /// plenty of text a guardrail declines.
    @Test("A guardrail violation is not reported as a failure")
    func guardrailMapsToItsOwnCase() {
        let error = LanguageModelError.guardrailViolation(.init(debugDescription: "nope"))
        #expect(ArticleSummarizer.mapped(error) == .guardrailViolation)
    }

    @Test("A refusal reads the same as a guardrail")
    func refusalMapsToGuardrail() {
        let error = LanguageModelError.refusal(.init(explanation: "no", debugDescription: "no"))
        #expect(ArticleSummarizer.mapped(error) == .guardrailViolation)
    }

    /// Resolves on its own, the same as the availability check's reason.
    @Test("Missing model assets read as 'not ready'")
    func assetsUnavailableMapsToNotReady() {
        let error = SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "downloading"))
        #expect(ArticleSummarizer.mapped(error) == .unavailable(.modelNotReady))
    }

    /// The framework's own text says to "try a different language or locale",
    /// which a reader of someone else's article can't.
    @Test("An unsupported language gets its own wording")
    func unsupportedLanguageMapsToItsOwnCase() {
        let error = LanguageModelError.unsupportedLanguageOrLocale(
            .init(languageCode: .russian, debugDescription: "ru")
        )
        #expect(ArticleSummarizer.mapped(error) == .unsupportedLanguage)
    }

    @Test("Rate limiting reads as busy")
    func rateLimitedMapsToBusy() {
        let error = LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "slow down"))
        #expect(ArticleSummarizer.mapped(error) == .busy)
    }

    @Test("A timeout gets its own wording")
    func timeoutMapsToTimedOut() {
        let error = LanguageModelError.timeout(.init(debugDescription: "slow"))
        #expect(ArticleSummarizer.mapped(error) == .timedOut)
    }

    @Test("Other generation errors keep their description")
    func otherErrorsCarryTheirDetail() {
        let error = LanguageModelError.unsupportedGenerationGuide(
            .init(schemaName: nil, debugDescription: "guide")
        )
        guard case .generationFailed(let detail) = ArticleSummarizer.mapped(error) else {
            Issue.record("Expected a generation failure")
            return
        }
        #expect(!detail.isEmpty)
    }

    /// Misuse of a session, which a fresh session per summary can't commit —
    /// but if it happens it must still say something.
    @Test("Session misuse falls through with its description")
    func sessionErrorsCarryTheirDetail() {
        let error = LanguageModelSession.Error.concurrentRequests
        guard case .generationFailed(let detail) = ArticleSummarizer.mapped(error) else {
            Issue.record("Expected a generation failure")
            return
        }
        #expect(!detail.isEmpty)
    }

    @Test("Our own errors pass through unchanged")
    func ownErrorsPassThrough() {
        #expect(ArticleSummarizer.mapped(SummarizationError.emptyArticle) == .emptyArticle)
        #expect(
            ArticleSummarizer.mapped(SummarizationError.unavailable(.modelNotReady))
                == .unavailable(.modelNotReady)
        )
    }

    /// Private Cloud Compute's own errors (#76), which send the article to the
    /// on-device model instead. A refusal mustn't.
    @Test("Private Cloud Compute's errors map to outages, and the shared ones don't")
    func cloudErrorsMap() {
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        typealias Cloud = PrivateCloudComputeLanguageModel.Error
        #expect(
            PrivateCloudSummarizer.mapped(Cloud.networkFailure(.init(debugDescription: "")))
                == .cloudUnreachable
        )
        #expect(
            PrivateCloudSummarizer.mapped(Cloud.serviceUnavailable(.init(debugDescription: "")))
                == .cloudUnavailable
        )
        #expect(
            PrivateCloudSummarizer.mapped(
                Cloud.quotaLimitReached(.init(resetDate: reset, debugDescription: ""))
            ) == .cloudLimitReached(resetDate: reset)
        )
        for outage: SummarizationError in [
            .cloudUnreachable, .cloudUnavailable, .cloudLimitReached(resetDate: nil),
        ] {
            #expect(outage.isCloudOutage)
        }

        let refusal = PrivateCloudSummarizer.mapped(
            LanguageModelError.guardrailViolation(.init(debugDescription: "no"))
        )
        #expect(refusal == .guardrailViolation)
        #expect(!refusal.isCloudOutage)
    }

    @Test("Private Cloud Compute's availability maps to ours")
    func cloudAvailabilityMaps() {
        typealias Cloud = PrivateCloudComputeLanguageModel.Availability
        #expect(SummaryAvailability(Cloud.available) == .available)
        #expect(SummaryAvailability(Cloud.unavailable(.deviceNotEligible)) == .deviceNotEligible)
        #expect(SummaryAvailability(Cloud.unavailable(.systemNotReady)) == .modelNotReady)
    }

    @Test("Every error has user-facing text")
    func everyErrorReads() {
        let errors: [SummarizationError] = [
            .unavailable(.deviceNotEligible), .articleTooLong, .emptyArticle,
            .guardrailViolation, .unsupportedLanguage, .busy, .timedOut,
            .cloudUnreachable, .cloudUnavailable, .cloudLimitReached(resetDate: nil),
            .cloudLimitReached(resetDate: Date(timeIntervalSince1970: 1_800_000_000)),
            .generationFailed("detail"),
        ]
        for error in errors {
            #expect(error.localizedDescription.isEmpty == false)
        }
    }
}

/// HTML down to words. What the model is measured on and what it is given.
@Suite("Article plain text")
struct ArticlePlainTextTests {

    @Test("Tags go, text stays")
    func stripsTags() {
        let html = "<p>First para with <a href=\"https://example.com\">a link</a>.</p>"
        #expect(ArticlePlainText.from(html) == "First para with a link.")
    }

    /// Without this a run of `</p><p>` welds two sentences into one word, and
    /// the model reads "sentence oneSentence two".
    @Test("Block boundaries become line breaks")
    func blockElementsBreakLines() {
        let text = ArticlePlainText.from("<p>One.</p><p>Two.</p>")
        #expect(text == "One.\nTwo.")
        #expect(ArticlePlainText.from("a<br>b") == "a\nb")
    }

    @Test("Inline elements don't break a sentence")
    func inlineElementsDoNotBreak() {
        #expect(ArticlePlainText.from("<p>An <em>italic</em> word.</p>") == "An italic word.")
    }

    @Test("Script and style contents are dropped, not read")
    func dropsScriptAndStyle() {
        let html = """
            <p>Body.</p><script>var x = 1 < 2;</script><style>p { color: red }</style><p>End.</p>
            """
        #expect(ArticlePlainText.from(html) == "Body.\nEnd.")
    }

    /// A comment renders as nothing in WKWebView, so anything that survives
    /// this is text the model reads and the reader cannot see in the article.
    @Test("A comment is dropped whole, contents and all")
    func dropsComments() {
        #expect(ArticlePlainText.from("<!-- <p>hidden</p> -->visible") == "visible")
        // The `>` that used to end it early — the whole reason a comment needs
        // its own state rather than being scanned as a tag.
        #expect(ArticlePlainText.from("<p>a</p><!-- b > c -->") == "a")
        #expect(ArticlePlainText.from("<!---->kept") == "kept")
    }

    @Test("An empty comment ends where a browser ends it")
    func handlesAbruptlyClosedComment() {
        // `<!-->` is a complete comment per the parsing spec, not the start of
        // one. Reading it as unterminated would swallow the article.
        #expect(ArticlePlainText.from("<!-->text") == "text")
    }

    @Test("A doctype is still just a tag")
    func doctypeIsNotAComment() {
        // `<!` alone must not arm the comment state: only `<!--` does.
        #expect(ArticlePlainText.from("<!DOCTYPE html><p>Body.</p>") == "Body.")
    }

    @Test("An unterminated comment takes the rest with it")
    func unterminatedCommentSwallowsRemainder() {
        // Same rule as an unterminated `<script>`, and the same rule a browser
        // applies: everything after the opener is comment until proven
        // otherwise, and nothing proves otherwise here.
        #expect(ArticlePlainText.from("<p>Before.</p><!-- after") == "Before.")
    }

    @Test("A > inside an attribute doesn't end the tag early")
    func handlesQuotedAngleBrackets() {
        #expect(ArticlePlainText.from("<p title=\"a > b\">Text.</p>") == "Text.")
    }

    @Test("The entities feeds actually use are decoded")
    func decodesEntities() {
        #expect(ArticlePlainText.from("<p>Tom &amp; Jerry &mdash; &quot;hi&quot;</p>")
            == "Tom & Jerry — \"hi\"")
    }

    /// Feed HTML is indented for people reading source. Every one of those
    /// spaces would otherwise be measured against the budget and sent.
    @Test("Indentation and blank runs collapse")
    func collapsesWhitespace() {
        let html = """
            <div>
                <p>One.</p>

                <p>Two.</p>
            </div>
            """
        #expect(ArticlePlainText.from(html) == "One.\nTwo.")
    }

    @Test("The title leads, so the model isn't inferring the subject")
    func titleLeadsTheText() {
        let text = ArticlePlainText.forSummary(title: "Headline", html: "<p>Body.</p>")
        #expect(text == "Headline\n\nBody.")
    }

    @Test("A missing title or empty body doesn't leave stray blank lines")
    func handlesMissingPieces() {
        #expect(ArticlePlainText.forSummary(title: "   ", html: "<p>Body.</p>") == "Body.")
        #expect(ArticlePlainText.forSummary(title: "Headline", html: "<p>  </p>") == "Headline")
        #expect(ArticlePlainText.forSummary(title: "", html: "").isEmpty)
    }

    // MARK: Adversarial input

    /// The whitespace rules at the edges, rather than in the middle.
    ///
    /// Every other input in this suite is a well-formed fragment under a hundred
    /// bytes, which is how #42 lived here: this is a hand-rolled scanner over a
    /// string whose length *and shape* a feed publisher picks. These are the
    /// cases the streaming rewrite was checked against, and they pin the rules
    /// the two flags in `collapse` encode.
    @Test("The whitespace rules hold on input a publisher chose")
    func handlesAdversarialWhitespace() {
        // A CRLF is one Swift `Character`, not two, so it is a whitespace run
        // rather than a line break — the same answer the split-based version
        // gave, and worth pinning because it is not the obvious one.
        #expect(ArticlePlainText.from("<p>a\r\nb</p>") == "a b")
        // Non-breaking space is whitespace to `isWhitespace`, entity or literal.
        #expect(ArticlePlainText.from("<p>a\u{00A0}b</p>") == "a b")
        #expect(ArticlePlainText.from("<p>a&nbsp;&nbsp;b</p>") == "a b")
        // A combining mark is part of its character and never a separator.
        #expect(ArticlePlainText.from("<p>e\u{0301}  e\u{0301}</p>") == "e\u{0301} e\u{0301}")
        // Tabs and vertical tabs collapse like any other run.
        #expect(ArticlePlainText.from("<p>a\t\t\u{000B}b</p>") == "a b")
        // Nothing but boundaries: no text, and no newlines standing in for it.
        #expect(ArticlePlainText.from("<div>\n\n \t \n</div>").isEmpty)
        #expect(ArticlePlainText.from("<p></p><p></p>").isEmpty)
        // Empty blocks around real text leave no leading or trailing break.
        #expect(ArticlePlainText.from("<p></p><p>Only.</p><p></p>") == "Only.")
        // Whitespace-only lines between paragraphs are lines that go entirely.
        #expect(ArticlePlainText.from("<p>One.</p>   \n \t \n<p>Two.</p>") == "One.\nTwo.")
    }

    /// The shape of #42: one ordinary paragraph, then megabytes of markup that
    /// renders as nothing. About 47 KB on the wire gzipped.
    ///
    /// The output is what is asserted; the cost of producing it is what the test
    /// is for. The split-based `collapse` materialised a `Substring` per newline
    /// and held three collections live at once — around 500 MB on this input,
    /// and 2.1 GB on 32 MB of it, past jetsam's limit on every shipping iPhone.
    /// No memory assertion is needed to catch that: put the old spelling back
    /// and this test kills the test runner outright, which is exactly what it
    /// did to the app.
    ///
    /// Eight megabytes rather than the thirty-two the issue measured, because
    /// this has to run beside 500 other tests in one process.
    @Test("Megabytes of empty markup don't amplify")
    func hugeWhitespaceBodyStaysBounded() {
        let html = "<p>One real sentence.</p>" + String(repeating: "<p></p>", count: 1_200_000)
        #expect(html.utf8.count > 8_000_000)

        #expect(ArticlePlainText.from(html) == "One real sentence.")
    }

    /// The other half of the same input: real words, no markup, so the scanner
    /// walks all of it and the output is as large as the input.
    @Test("A body that is all words is still linear")
    func hugeTextBodyStaysLinear() {
        let paragraph = String(repeating: "word ", count: 200)
        let html = String(repeating: "<p>\(paragraph)</p>", count: 4_000)

        let text = ArticlePlainText.from(html)

        #expect(text.contains("word word"))
        // 4,000 paragraphs, one line each, each trimmed of its trailing space.
        #expect(text.split(separator: "\n").count == 4_000)
        #expect(!text.hasSuffix(" "))
    }
}
