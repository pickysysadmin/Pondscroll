//
//  ArticleReaderModelTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Pane 3's model. Two things are worth pinning: that opening an article marks
/// it read *through the queue*, and that "next" walks the ordering Pane 2 is
/// showing rather than anything it fetched for itself.
@Suite("Pane 3 reader model")
@MainActor
struct ArticleReaderModelTests {

    private struct Harness {
        let store: SwiftDataStore
        let queue: PendingOperationQueue
        let extractor: FakeFullTextExtractor
        let model: ArticleReaderModel
    }

    private func harness() throws -> Harness {
        let store = try makeTestStore()
        let queue = PendingOperationQueue(articles: store, operations: store)
        // The real extractor drives a `WKWebView` for its local case, which this
        // target cannot run at all — see `FakeFullTextExtractor`.
        let extractor = FakeFullTextExtractor()
        return Harness(
            store: store,
            queue: queue,
            extractor: extractor,
            model: ArticleReaderModel(articles: store, queue: queue, extractor: extractor)
        )
    }

    @discardableResult
    private func seed(
        _ store: SwiftDataStore,
        _ number: Int64,
        published: Date = TestDate.reference,
        isRead: Bool = false
    ) async throws -> String {
        let id = Sample.itemID(number)
        try await store.upsert([
            Sample.item(
                id: id,
                feedID: "feed/2",
                title: "Title \(number)",
                published: published,
                crawled: published,
                body: "<p>body</p>",
                isRead: isRead
            )
        ])
        return id
    }

    // MARK: - Marking read on open

    @Test("Opening an unread article marks it read and queues the push")
    func openMarksReadThroughTheQueue() async throws {
        // The queue, never `ArticleStore.setRead`: a local write with no queued
        // push is reverted by the next sync's read-by-absence pass.
        let harness = try harness()
        let id = try await seed(harness.store, 1)

        await harness.model.open(id)

        #expect(harness.model.article?.id == id)
        #expect(harness.model.article?.isRead == true)
        #expect(try await harness.store.article(id: id)?.isRead == true)

        let pending = try await harness.store.pendingOperations()
        #expect(pending.count == 1)
        #expect(pending.first?.kind == .markRead)
        #expect(pending.first?.targetID == id)
    }

    @Test("Opening an article that is already read queues nothing")
    func openOfReadArticleQueuesNothing() async throws {
        // Re-opening from the sticky row would otherwise enqueue a push per
        // visit, and the drain would send a stream of no-ops.
        let harness = try harness()
        let id = try await seed(harness.store, 1, isRead: true)

        await harness.model.open(id)

        #expect(harness.model.article?.isRead == true)
        #expect(try await harness.store.pendingOperations().isEmpty)
    }

    @Test("An article missing from the cache reports a failure rather than a blank reader")
    func missingArticleFails() async throws {
        let harness = try harness()

        await harness.model.open(Sample.itemID(99))

        #expect(harness.model.article == nil)
        #expect(harness.model.failure != nil)
    }

    @Test("The read toggle goes through the queue too")
    func toggleReadQueuesTheChange() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleRead()

        #expect(harness.model.article?.isRead == false)
        #expect(try await harness.store.article(id: id)?.isRead == false)
        let kinds = try await harness.store.pendingOperations().map(\.kind)
        // Coalesced on `targetID`, so the mark-read from opening is replaced.
        #expect(kinds == [.markUnread])
    }

    // MARK: - Full text

    private func seedWithURL(_ store: SwiftDataStore, _ number: Int64) async throws -> String {
        let id = Sample.itemID(number)
        try await store.upsert([
            Sample.item(
                id: id,
                url: "https://example.com/article/\(number)",
                body: "<p>the feed's short stub</p>"
            )
        ])
        return id
    }

    @Test("Tapping full text with nothing cached runs the on-device extractor")
    func firstTapExtractsLocally() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        #expect(!harness.model.isShowingExtracted)
        await harness.model.toggleFullText()

        #expect(harness.extractor.calls.map(\.source) == [.local])
        #expect(harness.model.isShowingExtracted)
        #expect(harness.model.bodyHTML == "<p>extracted</p>")
    }

    /// Which extractor a plain tap runs is Settings' choice, resolved by
    /// `FullTextExtractor.defaultSource`. The reader asks for it rather than
    /// assuming on-device.
    @Test("A tap runs the default extractor, not always the on-device one")
    func firstTapRunsTheDefaultSource() async throws {
        let harness = try harness()
        harness.extractor.availableSources = [.local, .remote(.mercury)]
        harness.extractor.defaultSource = .remote(.mercury)
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleFullText()

        #expect(harness.extractor.calls.map(\.source) == [.remote(.mercury)])
        #expect(harness.model.isShowingExtracted)
    }

    /// The result has to reach the cache, not just the view model — that is what
    /// survives closing the reader.
    @Test("An extraction is written through the store")
    func extractionIsCached() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)
        await harness.model.extract(using: .local)

        let stored = try await harness.store.article(id: id)
        #expect(stored?.extractedHTML == "<p>extracted</p>")
        #expect(harness.model.article?.extractedHTML == "<p>extracted</p>")
    }

    /// Chunk 6 made `ArticleWebView` reload on `documentID` and never on the
    /// HTML string, so the toggle only reloads if it moves this value.
    @Test("The document id differs between the original and the extraction")
    func documentIDFlips() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        let original = harness.model.documentID
        await harness.model.extract(using: .local)
        let extracted = harness.model.documentID

        #expect(original != extracted)
        #expect(original.hasPrefix(id))
        #expect(extracted.hasPrefix(id))
    }

    @Test("Tapping again goes back to the feed's own content, and back once more")
    func togglesBothWays() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)
        await harness.model.extract(using: .local)

        await harness.model.toggleFullText()
        #expect(!harness.model.isShowingExtracted)
        #expect(harness.model.bodyHTML == "<p>the feed's short stub</p>")

        await harness.model.toggleFullText()
        #expect(harness.model.isShowingExtracted)
        // Once cached, toggling back doesn't extract again.
        #expect(harness.extractor.calls.count == 1)
    }

    /// Having extracted an article once, coming back to the stub would be a
    /// regression rather than a choice.
    @Test("Reopening an article that was extracted shows the extraction")
    func reopeningShowsTheExtraction() async throws {
        let harness = try harness()
        let first = try await seedWithURL(harness.store, 1)
        let second = try await seedWithURL(harness.store, 2)

        await harness.model.open(first)
        await harness.model.extract(using: .local)

        await harness.model.open(second)
        #expect(!harness.model.isShowingExtracted)

        await harness.model.open(first)
        #expect(harness.model.isShowingExtracted)
        #expect(harness.extractor.calls.count == 1)
    }

    @Test("A chosen remote service is the one called")
    func remoteSourceIsHonoured() async throws {
        let harness = try harness()
        harness.extractor.availableSources = [.local, .remote(.fiveFilters)]
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        await harness.model.extract(using: .remote(.fiveFilters))
        #expect(harness.extractor.calls.map(\.source) == [.remote(.fiveFilters)])
        #expect(harness.model.availableSources == [.local, .remote(.fiveFilters)])
    }

    /// A failed extraction must leave the original readable — which is why this
    /// sets `extractionFailure` and not `failure`, the one that blanks the
    /// whole screen.
    @Test("A failed extraction leaves the original body showing")
    func failureKeepsTheOriginal() async throws {
        let harness = try harness()
        harness.extractor.result = .failure(ExtractionError.noArticleFound)
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleFullText()

        #expect(harness.model.extractionFailure != nil)
        #expect(harness.model.failure == nil)
        #expect(!harness.model.isShowingExtracted)
        #expect(harness.model.bodyHTML == "<p>the feed's short stub</p>")
    }

    @Test("An article with no link says so rather than calling an extractor")
    func noURLIsRefusedEarly() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleFullText()

        #expect(harness.extractor.calls.isEmpty)
        #expect(harness.model.extractionFailure != nil)
    }

    // MARK: - Reading progress

    /// `nil` is what the meter hides on, and the two ways a document says
    /// "there is no progress to draw" both have to land there.
    @Test("Nothing to scroll draws no meter")
    func unscrollableDocumentsClearTheMeter() throws {
        let model = try harness().model
        // Nothing measured yet.
        #expect(model.scrollProgress == nil)

        model.reportScrollProgress(0.5)
        #expect(model.scrollProgress == 0.5)

        // The script's sentinel for a document shorter than the viewport.
        model.reportScrollProgress(-1)
        #expect(model.scrollProgress == nil)

        model.reportScrollProgress(0.5)
        model.reportScrollProgress(nil)
        #expect(model.scrollProgress == nil)
    }

    /// The value arrives from JavaScript running against a feed's own HTML, and
    /// a view multiplies a width by it. The script clamps; this clamps again.
    @Test("The reported fraction is clamped to 0…1")
    func reportedProgressIsClamped() throws {
        let model = try harness().model

        model.reportScrollProgress(1.4)
        #expect(model.scrollProgress == 1)

        model.reportScrollProgress(0)
        #expect(model.scrollProgress == 0)

        model.reportScrollProgress(1)
        #expect(model.scrollProgress == 1)

        // A rubber-band overshoot that escaped the script's own clamp reads as
        // "no meter" rather than as a negative width.
        model.reportScrollProgress(-0.2)
        #expect(model.scrollProgress == nil)

        model.reportScrollProgress(0.5)
        model.reportScrollProgress(.nan)
        #expect(model.scrollProgress == nil)
    }
}
