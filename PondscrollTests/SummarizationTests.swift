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
        #expect(SummaryAvailability(.available) == .available)
        #expect(SummaryAvailability(.unavailable(.deviceNotEligible)) == .deviceNotEligible)
        #expect(
            SummaryAvailability(.unavailable(.appleIntelligenceNotEnabled))
                == .appleIntelligenceNotEnabled
        )
        #expect(SummaryAvailability(.unavailable(.modelNotReady)) == .modelNotReady)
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

/// Turning the framework's errors into the four the reader can say.
@Suite("Summary error mapping")
struct SummarizationErrorTests {

    private func context(_ text: String) -> LanguageModelSession.GenerationError.Context {
        .init(debugDescription: text)
    }

    /// The backstop the plan asks for, caught regardless of what the pre-check
    /// decided — an estimate can be wrong, and the model's own accounting of
    /// prompt scaffolding needn't match the sum of two token counts.
    @Test("A blown context window becomes 'too long'")
    func contextWindowMapsToTooLong() {
        let error = LanguageModelSession.GenerationError.exceededContextWindowSize(context("too big"))
        #expect(ArticleSummarizer.mapped(error) == .articleTooLong)
    }

    /// Its own case because it isn't a malfunction. A security feed carries
    /// plenty of text a guardrail declines.
    @Test("A guardrail refusal is not reported as a failure")
    func guardrailMapsToItsOwnCase() {
        let error = LanguageModelSession.GenerationError.guardrailViolation(context("nope"))
        #expect(ArticleSummarizer.mapped(error) == .guardrailViolation)
    }

    @Test("Other generation errors keep their description")
    func otherErrorsCarryTheirDetail() {
        let error = LanguageModelSession.GenerationError.rateLimited(context("slow down"))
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

    @Test("Every error has user-facing text")
    func everyErrorReads() {
        let errors: [SummarizationError] = [
            .unavailable(.deviceNotEligible), .articleTooLong, .emptyArticle,
            .guardrailViolation, .generationFailed("detail"),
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
}
