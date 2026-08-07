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

    @Test("An article read today survives, however long ago it was crawled")
    func prunesOnReadTimeNotCrawlTime() async throws {
        // The bug behind issue 12, and the reason the slider read as inert.
        //
        // Feeds routinely hand over posts that are already weeks old, so this is
        // the ordinary case rather than a corner: read a 40-day-old article with
        // a week of retention set and pruning on `crawledAt` deleted it at the
        // very next sync. It has to survive — the week is a week from the *read*.
        //
        // Marked read through `setRead` rather than upserted read, because that
        // is the path a tap takes and the only one that knows the read moment.
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(40), isRead: false),
        ])
        try await store.setRead(Sample.itemID(1), true)

        try await store.prune(readBefore: TestDate.daysAgo(7))

        #expect(try await remainingIDs(store) == [Sample.itemID(1)])
    }

    @Test("A read article with no stored read time falls back to its crawl date")
    func unstampedReadArticlesFallBackToCrawlTime() async throws {
        // `readAt` has been on the model since Chunk 2 but nothing consumed it
        // until retention did, so a store written by an earlier build holds read
        // rows with no stamp. They have to age out on *something*, and the crawl
        // date is the same fallback a server-side read import uses.
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(40), isRead: true),
            Sample.item(id: Sample.itemID(2), crawled: TestDate.daysAgo(10), isRead: true),
        ])
        try await store.clearReadTimestamps()

        try await store.prune(readBefore: TestDate.daysAgo(30))

        #expect(try await remainingIDs(store) == [Sample.itemID(2)])
    }

    @Test("A retention setting of 0 days clears every read article")
    func zeroDaysPrunesEverythingRead() async throws {
        // At `never` the boundary is now, and every read article — including one
        // crawled seconds ago — goes.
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

    // MARK: - The retention setting

    @Test("Choosing a retention policy deletes nothing by itself")
    func changingRetentionPrunesNothing() async throws {
        // `never` means "delete every read article", so applying a choice the
        // moment it is made would leave no room to look at it and change your
        // mind. It takes effect at the next prune instead.
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(40), isRead: true),
        ])
        let pruner = CachePruner(articles: store, policy: .oneMonth)

        await pruner.setPolicy(.never)

        #expect(try await remainingIDs(store) == [Sample.itemID(1)])
    }

    @Test("The next prune uses the new retention policy")
    func retentionAppliesAtTheNextPrune() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(20), isRead: true),
            Sample.item(id: Sample.itemID(2), crawled: TestDate.daysAgo(3), isRead: true),
        ])
        let pruner = CachePruner(articles: store, policy: .oneMonth)

        try await pruner.prune(now: TestDate.reference)
        #expect(try await remainingIDs(store) == [Sample.itemID(1), Sample.itemID(2)])

        await pruner.setPolicy(.oneWeek)
        try await pruner.prune(now: TestDate.reference)

        #expect(try await remainingIDs(store) == [Sample.itemID(2)])
    }

    @Test("Always keeps read articles at any age")
    func alwaysNeverPrunes() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(3650), isRead: true),
        ])
        let pruner = CachePruner(articles: store, policy: .always)

        try await pruner.prune(now: TestDate.reference)

        #expect(try await remainingIDs(store) == [Sample.itemID(1)])
    }

    @Test("Never clears every read article at the next prune")
    func neverPrunesEverythingRead() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), crawled: TestDate.daysAgo(1), isRead: true),
            Sample.item(id: Sample.itemID(2), crawled: TestDate.daysAgo(1), isRead: false),
        ])
        let pruner = CachePruner(articles: store, policy: .never)

        try await pruner.prune(now: TestDate.reference)

        #expect(try await remainingIDs(store) == [Sample.itemID(2)])
    }
}

@Suite("Retention policy")
struct RetentionPolicyTests {

    @Test("Every case round-trips through its day count")
    func rawValuesRoundTrip() {
        for policy in RetentionPolicy.allCases {
            #expect(RetentionPolicy(rawValue: policy.rawValue) == policy)
        }
    }

    @Test("Always has no horizon; every other case has one")
    func alwaysHasNoCutoff() {
        #expect(RetentionPolicy.always.days == nil)
        #expect(RetentionPolicy.always.cutoff(from: TestDate.reference) == nil)

        #expect(RetentionPolicy.never.cutoff(from: TestDate.reference) == TestDate.reference)
        #expect(RetentionPolicy.oneWeek.cutoff(from: TestDate.reference) == TestDate.daysAgo(7))
    }

    @Test("A slider value no case names snaps to the nearest one")
    func unknownValuesSnapToNearest() {
        // The key held a free 0–30 slider before the picker existed, so this is
        // what an existing install upgrades through. Snapping to the nearest
        // case rather than the default keeps 12 at two weeks instead of
        // silently widening it to a month.
        #expect(RetentionPolicy.nearest(toDays: 12) == .twoWeeks)
        #expect(RetentionPolicy.nearest(toDays: 25) == .oneMonth)
        #expect(RetentionPolicy.nearest(toDays: 0) == .never)

        // An exact tie — 5 is two days from both 3 days and a week — goes to the
        // longer window. Rounding down would delete articles at the next sync,
        // and that is the direction that can't be undone.
        #expect(RetentionPolicy.nearest(toDays: 5) == .oneWeek)
        #expect(RetentionPolicy.nearest(toDays: 22) == .oneMonth)
    }

    @Test("Junk from another device's build lands somewhere safe")
    func hostileValuesAreSafe() {
        // The value round-trips through iCloud key-value storage, so another
        // build can write anything at all. `always`'s own sentinel is the only
        // negative with a meaning; the rest clamp to `never` rather than being
        // read as a request to keep everything forever.
        #expect(RetentionPolicy.nearest(toDays: -1) == .always)
        #expect(RetentionPolicy.nearest(toDays: -5) == .never)
        #expect(RetentionPolicy.nearest(toDays: 9_000) == .oneMonth)
    }

    @Test("Always and Never lead the picker")
    func pickerOrderMatchesReeder() {
        #expect(RetentionPolicy.allCases.first == .always)
        #expect(RetentionPolicy.allCases.dropFirst().first == .never)
        #expect(RetentionPolicy.allCases.count == 8)
    }
}
