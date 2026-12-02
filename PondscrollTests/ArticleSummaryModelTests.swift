//
//  ArticleSummaryModelTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import FoundationModels
@testable import Pondscroll

/// The store's half of Chunk 9. Same shape and same reasoning as Chunk 8's
/// extraction setter, including the reason it isn't part of `upsert`.
@Suite("Summary storage")
struct AISummaryStoreTests {

    private func seed(_ store: SwiftDataStore, id: String) async throws {
        try await store.upsert([Sample.item(id: id, title: "Original", body: "<p>stub</p>")])
    }

    @Test("The setter writes and clears")
    func setsAndClears() async throws {
        let store = try makeTestStore()
        let id = Sample.itemID(1)
        try await seed(store, id: id)

        try await store.setAISummary("Three sentences.", id: id)
        #expect(try await store.article(id: id)?.aiSummary == "Three sentences.")

        try await store.setAISummary(nil, id: id)
        #expect(try await store.article(id: id)?.aiSummary == nil)
    }

    @Test("Either id form reaches the same row")
    func acceptsEitherIDForm() async throws {
        let store = try makeTestStore()
        try await seed(store, id: Sample.itemID(7))

        try await store.setAISummary("Summary.", id: Sample.decimalItemID(7))
        #expect(try await store.article(id: Sample.itemID(7))?.aiSummary == "Summary.")
    }

    @Test("An id that isn't cached is a no-op rather than a throw")
    func unknownIDIsIgnored() async throws {
        let store = try makeTestStore()
        try await store.setAISummary("Summary.", id: Sample.itemID(404))
        #expect(try await store.article(id: Sample.itemID(404)) == nil)
    }

    /// A summary costs a run of the on-device model. A re-sync of the same
    /// article must not throw that away — `Article.apply` leaves `aiSummary`
    /// alone for exactly this reason.
    @Test("A summary survives the article being re-synced")
    func survivesAReupsert() async throws {
        let store = try makeTestStore()
        let id = Sample.itemID(1)
        try await seed(store, id: id)
        try await store.setAISummary("Cached summary.", id: id)

        try await store.upsert([
            Sample.item(id: id, title: "Retitled by the server", body: "<p>new stub</p>")
        ])

        let article = try await store.article(id: id)
        #expect(article?.title == "Retitled by the server")
        #expect(article?.aiSummary == "Cached summary.")
    }
}

/// The summarize control: what makes it appear, what greys it out, what reaches
/// the model, and what happens to the answer.
@Suite("Summary model")
@MainActor
struct ArticleSummaryModelTests {

    private struct Harness {
        let store: SwiftDataStore
        let summarizer: FakeSummarizer
        let settings: AppSettings
        let model: ArticleSummaryModel
    }

    private func harness(
        plainText: @escaping @Sendable (String, String) async -> String
            = ArticleSummaryModel.plainText(title:html:)
    ) throws -> Harness {
        let store = try makeTestStore()
        let summarizer = FakeSummarizer()
        let settings = AppSettings(storage: InMemorySettingsStore())
        return Harness(
            store: store,
            summarizer: summarizer,
            settings: settings,
            model: ArticleSummaryModel(
                articles: store,
                summarizer: summarizer,
                settings: settings,
                plainText: plainText
            )
        )
    }

    @discardableResult
    private func seed(
        _ store: SwiftDataStore,
        id: String = Sample.itemID(1),
        title: String = "Headline",
        body: String = "<p>Article body.</p>"
    ) async throws -> ArticleSnapshot {
        try await store.upsert([Sample.item(id: id, title: title, body: body)])
        return try #require(try await store.article(id: id))
    }

    // MARK: Availability gating

    /// The plan is explicit: hide the button rather than show a dead one. The
    /// bar therefore has two shapes, and this is what chooses between them.
    @Test("The button is hidden on a device that can't run the model")
    func hiddenWhenUnavailable() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)

        for reason: SummaryAvailability in [
            .deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady, .unknown,
        ] {
            harness.summarizer.availability = reason
            await harness.model.prepare(article: article, html: article.contentHTML)
            #expect(!harness.model.isButtonVisible)
            // Nothing was measured either: the pre-check needs the model.
            #expect(harness.model.lengthCheck == nil)
        }

        harness.summarizer.availability = .available
        await harness.model.prepare(article: article, html: article.contentHTML)
        #expect(harness.model.isButtonVisible)
    }

    /// The scan is the expensive half of `prepare` and it runs on the main
    /// actor. On a simulator, an Intel Mac or a pre-A17 iPhone it can never
    /// produce anything, so `prepare` returns before it — and clears the text it
    /// is no longer standing behind, rather than leaving the previous article's.
    /// Same class as #39 and #40; the third step of #42.
    @Test("An unavailable model skips the scan and keeps no stale text")
    func unavailableModelDoesNotScan() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)

        await harness.model.prepare(article: article, html: article.contentHTML)
        // Available: the body was scanned, so the button has something to act on.
        #expect(!harness.model.isButtonDisabled)

        harness.summarizer.availability = .deviceNotEligible
        await harness.model.prepare(article: article, html: article.contentHTML)

        // Nothing was scanned this time, and the previous scan didn't survive.
        #expect(harness.model.isButtonDisabled)
        #expect(harness.model.lengthCheck == nil)
    }

    /// The scan runs off the main actor (#90), so the reader can move to another
    /// article while it's still going. The first article's text arriving late
    /// must not replace the second's, nor be measured.
    @Test("An article opened mid-scan wins over the one it replaced")
    func laterPrepareWinsOverSlowScan() async throws {
        let gate = ScanGate()
        let harness = try harness { title, html in
            if title == "First" { await gate.wait() }
            return ArticlePlainText.forSummary(title: title, html: html)
        }
        let first = try await seed(
            harness.store, id: Sample.itemID(1), title: "First", body: "<p>Old body.</p>"
        )
        let second = try await seed(
            harness.store, id: Sample.itemID(2), title: "Second", body: "<p>New body.</p>"
        )

        let opening = Task { await harness.model.prepare(article: first, html: first.contentHTML) }
        #expect(await waitUntil { gate.isWaiting })
        // Mid-scan: nothing from any earlier article is left to summarize.
        #expect(harness.model.isButtonDisabled)

        await harness.model.prepare(article: second, html: second.contentHTML)
        gate.open()
        await opening.value

        #expect(harness.model.articleID == second.id)
        #expect(harness.summarizer.measured.map(\.text) == ["Second\n\nNew body."])
        #expect(!harness.model.isButtonDisabled)
    }

    /// `modelNotReady` resolves on its own and Apple Intelligence can be
    /// switched off in System Settings while Pondscroll is open beside it, so
    /// the answer from launch is not good enough.
    @Test("Availability is re-read before generating, not only at prepare")
    func availabilityIsRecheckedBeforeGenerating() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        await harness.model.prepare(article: article, html: article.contentHTML)

        harness.summarizer.availability = .appleIntelligenceNotEnabled
        await harness.model.summarizeIfNeeded()

        #expect(harness.summarizer.prompts.isEmpty)
        guard case .failed(let message) = harness.model.phase else {
            Issue.record("Expected a failure")
            return
        }
        #expect(message == SummaryAvailability.appleIntelligenceNotEnabled.message)
    }

    // MARK: The length pre-check

    @Test("An article over the threshold greys the button and says why")
    func tooLongDisablesTheButton() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        harness.summarizer.lengthCheck = SummaryLengthCheck(
            tokens: 4_000, budget: 3_072, isExact: true
        )

        await harness.model.prepare(article: article, html: article.contentHTML)

        #expect(harness.model.isButtonVisible)
        #expect(harness.model.isTooLong)
        #expect(harness.model.isButtonDisabled)
        #expect(harness.model.disabledExplanation?.isEmpty == false)
        // Greyed out but still tappable: the tap is what shows the
        // explanation (Issue 114).
        #expect(harness.model.isButtonTappable)
    }

    @Test("An article under the threshold leaves it usable and unexplained")
    func shortArticleIsUsable() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)

        await harness.model.prepare(article: article, html: article.contentHTML)

        #expect(!harness.model.isTooLong)
        #expect(!harness.model.isButtonDisabled)
        #expect(harness.model.disabledExplanation == nil)
        #expect(harness.model.isButtonTappable)
    }

    @Test("The pre-check refuses without reaching the model")
    func tooLongNeverCallsTheModel() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        harness.summarizer.lengthCheck = SummaryLengthCheck(
            tokens: 4_000, budget: 3_072, isExact: true
        )
        await harness.model.prepare(article: article, html: article.contentHTML)

        await harness.model.summarizeIfNeeded()

        #expect(harness.summarizer.prompts.isEmpty)
        #expect(harness.model.phase == .failed(SummarizationError.articleTooLong.localizedDescription))
    }

    @Test("An article with no text at all is refused too")
    func emptyArticleIsRefused() async throws {
        let harness = try harness()
        let article = try await seed(harness.store, title: "", body: "")

        await harness.model.prepare(article: article, html: "")

        #expect(harness.model.isButtonDisabled)
        // Nothing to explain, so nothing to tap for either.
        #expect(!harness.model.isButtonTappable)
        await harness.model.summarizeIfNeeded()
        #expect(harness.summarizer.prompts.isEmpty)
    }

    // MARK: What reaches the model

    /// Chunk 7 owns the prompt; Chunk 9 only reads it. This is what pins that
    /// the string in Settings is the string the session is instructed with.
    @Test("The user's system prompt is what the session is given")
    func settingsPromptReachesTheModel() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        await harness.model.prepare(article: article, html: article.contentHTML)

        await harness.model.summarizeIfNeeded()
        #expect(harness.summarizer.prompts.last?.instructions == AppSettings.defaultAISystemPrompt)

        harness.settings.aiSystemPrompt = "One sentence only."
        await harness.model.regenerate()
        #expect(harness.summarizer.prompts.last?.instructions == "One sentence only.")
    }

    /// Both halves of the window: a long custom prompt eats into what's left
    /// for the article, so the pre-check has to see it as well.
    @Test("The prompt is measured alongside the article")
    func promptIsMeasuredToo() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        harness.settings.aiSystemPrompt = "Custom instructions."

        await harness.model.prepare(article: article, html: article.contentHTML)

        #expect(harness.summarizer.measured.last?.instructions == "Custom instructions.")
    }

    /// The article on screen and the text the model reads have to agree. The
    /// reader hands over `bodyHTML`, which is the extraction when one is being
    /// shown and the feed's own content otherwise.
    @Test("The body handed in is the body measured and sent, markup removed")
    func bodyReachesTheModelAsText() async throws {
        let harness = try harness()
        let article = try await seed(harness.store, title: "Headline", body: "<p>Feed stub.</p>")

        await harness.model.prepare(article: article, html: "<p>Recovered full text.</p>")
        await harness.model.summarizeIfNeeded()

        #expect(harness.summarizer.measured.last?.text == "Headline\n\nRecovered full text.")
        #expect(harness.summarizer.prompts.last?.text == "Headline\n\nRecovered full text.")
    }

    // MARK: Streaming and caching

    @Test("The summary is streamed, then cached")
    func streamsThenCaches() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        await harness.model.prepare(article: article, html: article.contentHTML)

        await harness.model.summarizeIfNeeded()

        #expect(harness.model.summary == "Short summary of the article.")
        #expect(harness.model.phase == .finished)
        #expect(
            try await harness.store.article(id: article.id)?.aiSummary
                == "Short summary of the article."
        )
    }

    /// Cumulative snapshots, so the sheet fills in as the model writes rather
    /// than appearing all at once at the end.
    @Test("Each snapshot is published as it arrives")
    func publishesProgressively() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        harness.summarizer.isManual = true
        await harness.model.prepare(article: article, html: article.contentHTML)

        let running = Task { await harness.model.summarizeIfNeeded() }
        #expect(await waitUntil { harness.model.phase == .streaming })

        harness.summarizer.emit("The article")
        #expect(await waitUntil { harness.model.summary == "The article" })

        harness.summarizer.emit("The article says something.")
        #expect(await waitUntil { harness.model.summary == "The article says something." })

        harness.summarizer.finishStream()
        await running.value
        #expect(harness.model.phase == .finished)
    }

    /// The model is expensive and its answer was already paid for.
    @Test("A cached summary is shown without touching the model")
    func cachedSummaryIsNotRegenerated() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        try await harness.store.setAISummary("Cached summary.", id: article.id)
        let refreshed = try #require(try await harness.store.article(id: article.id))

        await harness.model.prepare(article: refreshed, html: refreshed.contentHTML)
        #expect(harness.model.summary == "Cached summary.")
        #expect(harness.model.isCached)
        #expect(harness.model.phase == .finished)

        await harness.model.summarizeIfNeeded()
        #expect(harness.summarizer.prompts.isEmpty)
        #expect(harness.model.summary == "Cached summary.")
    }

    @Test("Regenerating replaces the cached summary")
    func regenerateReplacesTheCache() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        try await harness.store.setAISummary("Old summary.", id: article.id)
        let refreshed = try #require(try await harness.store.article(id: article.id))
        await harness.model.prepare(article: refreshed, html: refreshed.contentHTML)

        await harness.model.regenerate()

        #expect(harness.summarizer.prompts.count == 1)
        #expect(harness.model.summary == "Short summary of the article.")
        #expect(!harness.model.isCached)
        #expect(
            try await harness.store.article(id: article.id)?.aiSummary
                == "Short summary of the article."
        )
    }

    /// A cached summary keeps the button live on an article that is now too
    /// long to regenerate. Refusing to show work already done would be a
    /// strange kind of correctness.
    @Test("A cached summary survives the article being over the threshold")
    func cachedSummaryOutlivesTheThreshold() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        try await harness.store.setAISummary("Cached summary.", id: article.id)
        let refreshed = try #require(try await harness.store.article(id: article.id))
        harness.summarizer.lengthCheck = SummaryLengthCheck(
            tokens: 9_000, budget: 3_072, isExact: true
        )

        await harness.model.prepare(article: refreshed, html: refreshed.contentHTML)

        #expect(harness.model.isTooLong)
        #expect(!harness.model.isButtonDisabled)
        #expect(harness.model.disabledExplanation == nil)
    }

    // MARK: Failure

    /// The backstop. The pre-check said it fitted and the model disagreed —
    /// believe the model, and grey the button rather than inviting a second
    /// identical failure.
    @Test("A blown context window is caught and greys the button")
    func exceededContextWindowIsCaught() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        await harness.model.prepare(article: article, html: article.contentHTML)
        harness.summarizer.failure = LanguageModelError
            .contextSizeExceeded(.init(contextSize: 4_096, tokenCount: 5_000, debugDescription: "over"))

        await harness.model.summarizeIfNeeded()

        #expect(harness.model.phase == .failed(SummarizationError.articleTooLong.localizedDescription))
        #expect(harness.model.isTooLong)
        #expect(harness.model.isButtonDisabled)
        #expect(try await harness.store.article(id: article.id)?.aiSummary == nil)
    }

    @Test("A failed generation caches nothing")
    func failureCachesNothing() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        await harness.model.prepare(article: article, html: article.contentHTML)
        harness.summarizer.failure = LanguageModelError
            .guardrailViolation(.init(debugDescription: "declined"))

        await harness.model.summarizeIfNeeded()

        #expect(
            harness.model.phase
                == .failed(SummarizationError.guardrailViolation.localizedDescription)
        )
        #expect(harness.model.summary.isEmpty)
        #expect(try await harness.store.article(id: article.id)?.aiSummary == nil)
    }

    /// A cancelled `AsyncThrowingStream` ends its iteration rather than
    /// throwing, so without an explicit check a half-written summary would be
    /// marked finished and written to the cache as if it were whole.
    @Test("A cancelled stream caches nothing")
    func cancellationCachesNothing() async throws {
        let harness = try harness()
        let article = try await seed(harness.store)
        harness.summarizer.isManual = true
        await harness.model.prepare(article: article, html: article.contentHTML)

        let running = Task { await harness.model.summarizeIfNeeded() }
        #expect(await waitUntil { harness.model.phase == .streaming })
        harness.summarizer.emit("Half a sum")
        #expect(await waitUntil { harness.model.summary == "Half a sum" })

        harness.model.cancel()
        await running.value

        #expect(try await harness.store.article(id: article.id)?.aiSummary == nil)
    }

    /// Closing one article and opening another can outrun the model. Whatever
    /// the old article's stream eventually says must not land on the new one.
    @Test("Moving to another article abandons the summary in flight")
    func movingOnDiscardsTheStream() async throws {
        let harness = try harness()
        let first = try await seed(harness.store, id: Sample.itemID(1), title: "First")
        let second = try await seed(harness.store, id: Sample.itemID(2), title: "Second")
        harness.summarizer.isManual = true
        await harness.model.prepare(article: first, html: first.contentHTML)

        let running = Task { await harness.model.summarizeIfNeeded() }
        #expect(await waitUntil { harness.model.phase == .streaming })

        harness.summarizer.isManual = false
        await harness.model.prepare(article: second, html: second.contentHTML)
        harness.summarizer.emit("Summary of the first article.")
        harness.summarizer.finishStream()
        await running.value

        #expect(harness.model.articleID == second.id)
        #expect(harness.model.summary.isEmpty)
        #expect(try await harness.store.article(id: first.id)?.aiSummary == nil)
        #expect(try await harness.store.article(id: second.id)?.aiSummary == nil)
    }
}

/// Holds a scan open until the test lets it go, so the order of two prepares is
/// chosen rather than raced.
@MainActor
private final class ScanGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var isOpen = false

    var isWaiting: Bool { waiter != nil }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func open() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }
}
