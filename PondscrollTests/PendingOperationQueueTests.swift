//
//  PendingOperationQueueTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import SwiftData
@testable import Pondscroll

@Suite("Pending operation queue")
struct PendingOperationQueueTests {

    private func makeQueue(_ store: SwiftDataStore) -> PendingOperationQueue {
        PendingOperationQueue(articles: store, operations: store)
    }

    private func seed(
        _ store: SwiftDataStore,
        _ number: Int64,
        feedID: String = "feed/2",
        isRead: Bool = false,
        crawled: Date = TestDate.reference
    ) async throws -> String {
        let id = Sample.itemID(number)
        try await store.upsert([
            Sample.item(id: id, feedID: feedID, crawled: crawled, isRead: isRead)
        ])
        return id
    }

    // MARK: - Enqueuing

    @Test("A mark writes locally first, so the UI never waits on the network")
    func markWritesLocallyAndQueues() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        let id = try await seed(store, 1)

        try await queue.setRead(id, true)

        #expect(try await store.article(id: id)?.isRead == true)
        let pending = try await queue.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.kind == .markRead)
        #expect(pending.first?.targetID == id)
    }

    @Test("A decimal id is canonicalized before it's queued")
    func decimalIDIsCanonicalized() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        let id = try await seed(store, 1)

        try await queue.setRead(Sample.decimalItemID(1), true)

        // The push sends whatever is stored here, and the server accepts either
        // form — but the pull's exclusion set is matched against the store's ids.
        #expect(try await queue.pending().first?.targetID == id)
    }

    @Test("Toggling one article repeatedly leaves a single operation")
    func togglingCoalesces() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        let id = try await seed(store, 1)

        try await queue.setRead(id, true)
        try await queue.setRead(id, false)
        try await queue.setRead(id, true)

        let pending = try await queue.pending()
        // Three taps, one round trip. Without coalescing the queue grows for as
        // long as the user keeps tapping.
        #expect(pending.count == 1)
        #expect(pending.first?.kind == .markRead)
    }

    // MARK: - Mark all as read

    @Test("Mark-all-as-read queues the scope's newest crawledAt, not the current time")
    func markAllUsesNewestCrawledAt() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)

        let newest = TestDate.daysAgo(1)
        _ = try await seed(store, 1, crawled: TestDate.daysAgo(3))
        _ = try await seed(store, 2, crawled: newest)

        let cutoff = try await queue.markAllRead(in: .all)

        #expect(cutoff == newest)
        let operation = try #require(try await queue.pending().first)
        #expect(operation.kind == .markAllRead)
        #expect(operation.beforeTimestamp == newest)
        // `.now` would also sweep up whatever the server ingested between the
        // tap and the request landing — articles the user never saw.
        #expect(operation.streamID == StreamID.readingList.rawValue)
    }

    // THREAT-MODEL I24
    @Test("A future crawl time can't push the mark-all cutoff past now")
    func markAllCutoffIsBoundedAtNow() async throws {
        let store = try makeTestStore()
        let now = TestDate.reference
        let queue = PendingOperationQueue(articles: store, operations: store, now: { now })

        // Year 2199: inside what `crawledAt` accepts, and reachable on a server
        // that omits `crawlTimeMsec`, since the fallback is the publisher's own
        // `published`. `newestCrawledAt` sorts descending with a fetch limit of
        // one, so this single row wins the cutoff for the entire scope — and
        // unbounded it goes out as a `ts` that marks the account read on every
        // device. Seeded with an explicit crawl time so the row is what an older
        // build would have written and left in a durable store.
        _ = try await seed(store, 1, crawled: TestDate.daysAgo(1))
        _ = try await seed(store, 2, crawled: Date(timeIntervalSince1970: 7_226_582_400))

        let cutoff = try await #require(queue.markAllRead(in: .all))

        #expect(cutoff == now)
        #expect(try await queue.pending().first?.beforeTimestamp == now)
    }

    @Test("Mark-all-as-read only touches its own scope")
    func markAllIsScoped() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)

        let inScope = try await seed(store, 1, feedID: "feed/2")
        let elsewhere = try await seed(store, 2, feedID: "feed/3")

        try await queue.markAllRead(in: .feed("feed/2"))

        #expect(try await store.article(id: inScope)?.isRead == true)
        #expect(try await store.article(id: elsewhere)?.isRead == false)
        #expect(try await queue.pending().first?.streamID == "feed/2")
    }

    @Test("Mark-all-as-read on an empty scope queues nothing")
    func markAllOnEmptyScopeIsANoOp() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        _ = try await seed(store, 1, isRead: true)

        let cutoff = try await queue.markAllRead(in: .all)

        // Nothing unread means nothing to mark, and a queued operation with no
        // cutoff would be pushed as `.now` or dropped.
        #expect(cutoff == nil)
        #expect(try await queue.pending().isEmpty)
    }

    @Test("A category scope resolves to its label stream")
    func categoryScopeMapsToLabelStream() async throws {
        #expect(PendingOperationQueue.stream(for: .all) == .readingList)
        #expect(PendingOperationQueue.stream(for: .feed("feed/2")).rawValue == "feed/2")
        #expect(
            PendingOperationQueue.stream(for: .category("user/-/label/Category&3")).rawValue
                == "user/-/label/Category&3"
        )
    }

    // MARK: - Draining

    @Test("Consecutive marks of the same kind go in one request")
    func sameKindMarksAreBatched() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        let api = MockGReaderAPI()

        let first = try await seed(store, 1)
        let second = try await seed(store, 2)
        try await queue.setRead(first, true)
        try await queue.setRead(second, true)

        let report = await queue.drain(pushingTo: api)

        #expect(report.pushed == 2)
        #expect(report.remaining == 0)
        let pushes = api.calls.filter(\.isPush)
        #expect(pushes.count == 1)
        #expect(pushes.first == .setRead(ids: [first, second], isRead: true))
        #expect(try await queue.pending().isEmpty)
    }

    @Test("Order is preserved across a change of kind")
    func orderSurvivesAcrossKinds() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        let api = MockGReaderAPI()

        let one = try await seed(store, 1)
        let two = try await seed(store, 2)
        try await queue.setRead(one, true)
        try await queue.markAllRead(in: .all)
        try await queue.setRead(two, false)

        _ = await queue.drain(pushingTo: api)

        // Mark-all-as-read followed by un-reading one article means something
        // different from the reverse, and the server can't reconstruct which was
        // meant. So batching never reorders across a kind boundary.
        let pushes = api.calls.filter(\.isPush)
        #expect(pushes.count == 3)
        if case .setRead(_, let isRead) = pushes[0] { #expect(isRead) } else { Issue.record("expected a mark-read first") }
        if case .markAllAsRead = pushes[1] {} else { Issue.record("expected mark-all-as-read second") }
        if case .setRead(_, let isRead) = pushes[2] { #expect(!isRead) } else { Issue.record("expected a mark-unread last") }
    }

    @Test("A failed push stops the drain and leaves the rest queued")
    func failureStopsTheDrain() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        let api = MockGReaderAPI()
        api.setReadError = GReaderError.httpFailure(status: 503)

        let id = try await seed(store, 1)
        _ = try await seed(store, 2)
        try await queue.setRead(id, true)
        try await queue.markAllRead(in: .all)

        let report = await queue.drain(pushingTo: api)

        #expect(report.didFail)
        #expect(report.pushed == 0)
        #expect(report.remaining == 2)
        // The mark-all was never attempted — pushing it past a failed earlier
        // operation would apply the user's changes out of order.
        #expect(!api.calls.contains { if case .markAllAsRead = $0 { true } else { false } })
        #expect(try await queue.pending().count == 2)
    }

    @Test("A drain against an unreachable server doesn't throw")
    func drainReportsRatherThanThrows() async throws {
        let store = try makeTestStore()
        let queue = makeQueue(store)
        let api = MockGReaderAPI()
        api.setReadError = URLError(.notConnectedToInternet)

        let id = try await seed(store, 1)
        try await queue.setRead(id, true)

        // Offline is the normal case for a reader, not an error state that
        // should abandon the rest of the sync.
        let report = await queue.drain(pushingTo: api)
        #expect(report.didFail)
        #expect(try await store.article(id: id)?.isRead == true)
    }

    // MARK: - Durability

    @Test("The queue survives a relaunch")
    func queueSurvivesRelaunch() async throws {
        // One container, two stores: the second stands in for the store a fresh
        // launch would build over the same file.
        let container = try PondscrollSchema.container(inMemory: true)

        let before = SwiftDataStore(modelContainer: container)
        let id = Sample.itemID(1)
        try await before.upsert([Sample.item(id: id)])
        try await PendingOperationQueue(articles: before, operations: before).setRead(id, true)

        let after = SwiftDataStore(modelContainer: container)
        let pending = try await PendingOperationQueue(articles: after, operations: after).pending()

        #expect(pending.count == 1)
        #expect(pending.first?.targetID == id)
        #expect(pending.first?.kind == .markRead)
        #expect(try await after.article(id: id)?.isRead == true)
    }
}
