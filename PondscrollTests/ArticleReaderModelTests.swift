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

    /// What Pane 2 would be showing, built the same way the list builds it.
    private func groups(_ snapshots: [ArticleSnapshot]) -> [ArticleGroup] {
        ArticleGrouping.groups(for: snapshots, now: TestDate.reference)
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

    // MARK: - Next article

    @Test("Next walks Pane 2's ordering, across group boundaries")
    func nextFollowsTheListOrder() async throws {
        let harness = try harness()
        let newest = try await seed(harness.store, 1, published: TestDate.reference)
        let middle = try await seed(harness.store, 2, published: TestDate.daysAgo(1))
        let oldest = try await seed(harness.store, 3, published: TestDate.daysAgo(2))

        let snapshots = try await harness.store.articles(
            matching: ArticleQuery(scope: .all, readFilter: .all, sort: .newestFirst)
        )
        let groups = groups(snapshots)
        // Three publish days, so this also crosses two date headers.
        #expect(groups.count == 3)

        #expect(ArticleReaderModel.next(after: newest, in: groups) == middle)
        #expect(ArticleReaderModel.next(after: middle, in: groups) == oldest)
    }

    @Test("Next is nil at the end of the list and for an article that isn't in it")
    func nextStopsAtTheEnd() async throws {
        let harness = try harness()
        let first = try await seed(harness.store, 1, published: TestDate.reference)
        let last = try await seed(harness.store, 2, published: TestDate.daysAgo(1))

        let snapshots = try await harness.store.articles(
            matching: ArticleQuery(scope: .all, readFilter: .all, sort: .newestFirst)
        )
        let groups = groups(snapshots)

        #expect(ArticleReaderModel.next(after: last, in: groups) == nil)
        // An article filtered out of the list — reached from a search that has
        // since been cleared, say — has no next in it.
        #expect(ArticleReaderModel.next(after: Sample.itemID(99), in: groups) == nil)
        #expect(ArticleReaderModel.next(after: first, in: groups) == last)
        #expect(ArticleReaderModel.next(after: first, in: []) == nil)
    }

    @Test("Next honours a narrowed list rather than the whole cache")
    func nextHonoursTheListsFilter() async throws {
        // The point of taking Pane 2's groups: with the unread filter or a
        // search narrowing the list, "next" has to agree with what's on screen.
        let harness = try harness()
        let first = try await seed(harness.store, 1, published: TestDate.reference)
        try await seed(harness.store, 2, published: TestDate.daysAgo(1), isRead: true)
        let thirdUnread = try await seed(harness.store, 3, published: TestDate.daysAgo(2))

        let unreadOnly = try await harness.store.articles(
            matching: ArticleQuery(scope: .all, readFilter: .unread, sort: .newestFirst)
        )

        // The read article sits between them in the cache and is skipped.
        #expect(ArticleReaderModel.next(after: first, in: groups(unreadOnly)) == thirdUnread)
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
}
