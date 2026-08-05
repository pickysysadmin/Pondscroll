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
        let model: ArticleReaderModel
    }

    private func harness() throws -> Harness {
        let store = try makeTestStore()
        let queue = PendingOperationQueue(articles: store, operations: store)
        return Harness(
            store: store,
            queue: queue,
            model: ArticleReaderModel(articles: store, queue: queue)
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
}
