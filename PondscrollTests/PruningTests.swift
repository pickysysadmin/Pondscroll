//
//  PruningTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Article store — pruning")
struct PruningTests {

    private func remainingIDs(_ store: SwiftDataStore) async throws -> Set<String> {
        Set(try await store.articles(matching: ArticleQuery(readFilter: .all)).map(\.id))
    }

    @Test("Read articles older than the boundary are deleted")
    func prunesOldReadArticles() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(40), isRead: true),
            Sample.item(id: Sample.itemID(2), crawled: TestDate.daysAgo(10), isRead: true),
        ])

        try await store.prune(readBefore: TestDate.daysAgo(30))

        #expect(try await remainingIDs(store) == [Sample.itemID(2)])
    }

    @Test("Unread articles are never pruned, at any age")
    func neverPrunesUnread() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(3650), isRead: false),
        ])

        try await store.prune(readBefore: TestDate.reference)

        #expect(try await remainingIDs(store) == [Sample.itemID(1)])
    }

    @Test("An article sitting exactly on the boundary survives")
    func boundaryIsExclusive() async throws {
        // The comparison is strictly less-than, so a retention window of N days
        // keeps an article crawled exactly N days ago.
        let store = try makeTestStore()
        let boundary = TestDate.daysAgo(30)
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: boundary, isRead: true),
            Sample.item(id: Sample.itemID(2), crawled: boundary.addingTimeInterval(-1), isRead: true),
        ])

        try await store.prune(readBefore: boundary)

        #expect(try await remainingIDs(store) == [Sample.itemID(1)])
    }

    @Test("A retention setting of 0 days clears every read article")
    func zeroDaysPrunesEverythingRead() async throws {
        // Retention is a 0–30 day slider. At 0 the boundary is now, and every
        // read article — including one crawled seconds ago — goes.
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(0.0001), isRead: true),
            Sample.item(id: Sample.itemID(2), crawled: TestDate.daysAgo(30), isRead: true),
            Sample.item(id: Sample.itemID(3), crawled: TestDate.daysAgo(30), isRead: false),
        ])

        try await store.prune(readBefore: TestDate.reference)

        #expect(try await remainingIDs(store) == [Sample.itemID(3)])
    }

    @Test("Pruning goes by crawledAt even when publishedAt says the opposite")
    func prunesOnCrawlTimeNotPublishDate() async throws {
        // Both halves of the trap, in one store:
        //
        // - A backfilling feed: published years ago, crawled yesterday. Pruning
        //   on publishedAt would delete it the day it arrived.
        // - A feed dating posts into the future: published next year, crawled
        //   long ago. Pruning on publishedAt would keep it forever.
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(
                id: Sample.itemID(1),
                published: TestDate.daysAgo(900),
                crawled: TestDate.daysAgo(1),
                isRead: true
            ),
            Sample.item(
                id: Sample.itemID(2),
                published: TestDate.daysAhead(365),
                crawled: TestDate.daysAgo(90),
                isRead: true
            ),
        ])

        try await store.prune(readBefore: TestDate.daysAgo(30))

        #expect(try await remainingIDs(store) == [Sample.itemID(1)])
    }

    @Test("Pruning an empty store is a no-op")
    func pruningEmptyStore() async throws {
        let store = try makeTestStore()
        try await store.prune(readBefore: TestDate.reference)
        #expect(try await remainingIDs(store).isEmpty)
    }

    @Test("Pruned articles stop counting toward unread totals only if they were unread")
    func pruningLeavesUnreadCountsIntact() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/2", crawled: TestDate.daysAgo(90), isRead: true),
            Sample.item(id: Sample.itemID(2), feedID: "feed/2", crawled: TestDate.daysAgo(90), isRead: false),
        ])

        try await store.prune(readBefore: TestDate.daysAgo(30))

        let counts = try await store.unreadCounts()
        #expect(counts.total == 1)
        #expect(counts.byFeed == ["feed/2": 1])
    }
}
