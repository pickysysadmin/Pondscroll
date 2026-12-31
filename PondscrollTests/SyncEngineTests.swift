//
//  SyncEngineTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import SwiftData
@testable import Pondscroll

/// The sync engine against a mock server and a real in-memory store.
///
/// The store is the real `SwiftDataStore` rather than a fake, because most of
/// what these tests are checking is exactly how the engine and the store divide
/// the work — a fake store would let a mistake about that pass.
@Suite("Sync engine")
struct SyncEngineTests {

    // MARK: - Rig

    private struct Rig {
        let api = MockGReaderAPI()
        let store: SwiftDataStore
        let queue: PendingOperationQueue
        let engine: SyncEngine

        init(
            maxUnreadIDs: Int = GReaderClient.maxUnreadIDs,
            maxReadBackfillIDs: Int = GReaderClient.maxReadBackfillIDs,
            policy: RetentionPolicy? = nil
        ) throws {
            let store = try makeTestStore()
            let queue = PendingOperationQueue(articles: store, operations: store)
            // No policy means no pruner, and no pruner means no read backfill
            // either — the two share the one window by construction.
            let pruner = policy.map { CachePruner(articles: store, policy: $0) }

            self.store = store
            self.queue = queue
            engine = SyncEngine(
                api: api,
                articles: store,
                feeds: store,
                queue: queue,
                pruner: pruner,
                maxUnreadIDs: maxUnreadIDs,
                maxReadBackfillIDs: maxReadBackfillIDs
            )
        }
    }

    /// Seeds the store with an article and returns its long-form id.
    @discardableResult
    private func seed(
        _ store: SwiftDataStore,
        _ number: Int64,
        feedID: String = "feed/2",
        isRead: Bool = false,
        crawled: Date = TestDate.reference,
        published: Date = TestDate.reference
    ) async throws -> String {
        let id = Sample.itemID(number)
        try await store.upsert([
            Sample.item(id: id, feedID: feedID, published: published, crawled: crawled, isRead: isRead)
        ])
        return id
    }

    // MARK: - Ordering

    @Test("Pending operations are pushed before anything is pulled")
    func pushRunsBeforePull() async throws {
        let rig = try Rig()
        let id = try await seed(rig.store, 1)
        try await rig.queue.setRead(id, true)

        rig.api.unreadIDsResult = []

        _ = try await rig.engine.sync()

        let calls = rig.api.calls
        let pushIndex = calls.lastIndex(where: \.isPush)
        let pullIndex = calls.firstIndex(where: \.isPull)
        let lastPush = try #require(pushIndex)
        let firstPull = try #require(pullIndex)
        // The pull overwrites local read state, so a change that hasn't reached
        // the server yet would be discarded if this order were reversed.
        #expect(lastPush < firstPull)
    }

    @Test("Categories are replaced before feeds")
    func categoriesReplacedBeforeFeeds() async throws {
        let rig = try Rig()
        rig.api.tagsResult = [Sample.folder("Technology")]
        rig.api.subscriptionsResult = [
            Sample.subscription(id: "feed/2", categoryID: StreamID.category("Technology").rawValue)
        ]

        _ = try await rig.engine.sync()

        let calls = rig.api.calls
        let tags = try #require(calls.firstIndex(of: .tags))
        let subscriptions = try #require(calls.firstIndex(of: .subscriptions))
        // Both calls are replace-not-merge, so reversing them leaves every feed
        // pointing at a category that was just deleted.
        #expect(tags < subscriptions)

        let feeds = try await rig.store.feeds()
        #expect(feeds.first?.categoryID == StreamID.category("Technology").rawValue)
    }

    // THREAT-MODEL I22
    @Test("An empty subscription list leaves the whole tree alone")
    func emptySubscriptionListSkipsTheTree() async throws {
        // `replaceFeeds` refuses the empty list on its own, but the categories
        // have to be skipped with it: replacing those alone would delete the
        // folder and leave the surviving feed pointing at a `categoryID` nothing
        // refreshes, which is the same as hiding it from Pane 1.
        let rig = try Rig()
        try await rig.store.replaceCategories(from: [Sample.folder("Technology")])
        try await rig.store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", categoryID: StreamID.category("Technology").rawValue)
        ])
        try await seed(rig.store, 1)

        rig.api.tagsResult = []
        rig.api.subscriptionsResult = []
        rig.api.unreadIDsResult = []

        _ = try await rig.engine.sync()

        #expect(try await rig.store.categories().map(\.id) == [StreamID.category("Technology").rawValue])
        #expect(try await rig.store.feeds().map(\.id) == ["feed/2"])
        #expect(try await rig.store.articles(matching: ArticleQuery(readFilter: .all)).count == 1)
    }

    // MARK: - The additive diff

    @Test("Bodies are fetched only for ids the store doesn't have")
    func onlyMissingBodiesAreFetched() async throws {
        let rig = try Rig()
        let cached = try await seed(rig.store, 1)
        let fresh = Sample.itemID(2)

        rig.api.unreadIDsResult = [cached, fresh]
        rig.api.contentsResult = [fresh: Sample.item(id: fresh, title: "New")]

        let report = try await rig.engine.sync()

        #expect(report.fetchedArticles == 1)
        let requested = rig.api.calls.compactMap { call -> [String]? in
            if case .contents(let ids) = call { return ids }
            return nil
        }
        #expect(requested == [[fresh]])
    }

    // THREAT-MODEL I2
    @Test("A body fetched by sync is sanitized before it's stored")
    func fetchedBodiesAreSanitized() async throws {
        // The sync path filters bodies before handing them to the store. If
        // that plumbing ever stops calling the sanitizer, this is what notices.
        let rig = try Rig()
        let id = Sample.itemID(1)

        rig.api.unreadIDsResult = [id]
        rig.api.contentsResult = [
            id: Sample.item(id: id, body: "<p>kept</p><script>alert(1)</script>")
        ]

        _ = try await rig.engine.sync()

        let body = try #require(try await rig.store.article(id: id)?.contentHTML)
        #expect(body.contains("kept"))
        #expect(!body.contains("<script"))
        #expect(!body.contains("alert"))
    }

    // MARK: - Reconciling read state

    @Test("A local unread article absent from the server's ids becomes read")
    func readByAbsence() async throws {
        let rig = try Rig()
        let readElsewhere = try await seed(rig.store, 1)
        let stillUnread = try await seed(rig.store, 2)

        // The server lists only one of the two as unread. The other was read on
        // another device, and nothing else in the sync would ever tell us.
        rig.api.unreadIDsResult = [stillUnread]

        let report = try await rig.engine.sync()

        #expect(report.markedRead == 1)
        #expect(try await rig.store.article(id: readElsewhere)?.isRead == true)
        #expect(try await rig.store.article(id: stillUnread)?.isRead == false)
    }

    @Test("A locally-read article the server still lists as unread goes back to unread")
    func unreadByPresence() async throws {
        let rig = try Rig()
        let readHere = try await seed(rig.store, 1, isRead: true)

        rig.api.unreadIDsResult = [readHere]

        let report = try await rig.engine.sync()

        // Marked unread on another device. It's already cached, so no body fetch
        // touches it, and `upsert` wouldn't change read state if one did.
        #expect(report.markedUnread == 1)
        #expect(try await rig.store.article(id: readHere)?.isRead == false)
    }

    @Test("The server wins where local and server disagree")
    func serverWinsOnConflict() async throws {
        let rig = try Rig()
        let localUnread = try await seed(rig.store, 1)
        let localRead = try await seed(rig.store, 2, isRead: true)

        // Exactly inverted from the local state, and with nothing queued the
        // server's view is the correct one.
        rig.api.unreadIDsResult = [localRead]

        _ = try await rig.engine.sync()

        #expect(try await rig.store.article(id: localUnread)?.isRead == true)
        #expect(try await rig.store.article(id: localRead)?.isRead == false)
    }

    @Test("The unread ids win over read state in a content payload")
    func idsWinOverContentPayloadReadState() async throws {
        let rig = try Rig()
        let id = Sample.itemID(1)

        // The ids call says unread; the body that comes back for it says read.
        // The two requests aren't atomic, so this race is normal — and only the
        // ids list is authoritative.
        rig.api.unreadIDsResult = [id]
        rig.api.contentsResult = [id: Sample.item(id: id, title: "Fresh", isRead: true)]

        let report = try await rig.engine.sync()

        #expect(report.fetchedArticles == 1)
        #expect(try await rig.store.article(id: id)?.isRead == false)
    }

    // MARK: - The pending-operation exclusion

    @Test("A failed push leaves its article untouched by the same sync's pull")
    func failedPushIsNotRevertedByThePull() async throws {
        let rig = try Rig()
        let id = try await seed(rig.store, 1, isRead: true)

        // The user marked it unread locally; the push fails, so the server still
        // thinks it's read and omits it from the unread ids.
        try await rig.queue.setRead(id, false)
        rig.api.setReadError = GReaderError.httpFailure(status: 503)
        rig.api.unreadIDsResult = []

        let report = try await rig.engine.sync()

        #expect(report.didPushFail)
        #expect(report.pendingOperations == 1)
        // Reverting here would throw away the user's change and look like a bug
        // in the app rather than an unreachable server.
        #expect(report.markedRead == 0)
        #expect(try await rig.store.article(id: id)?.isRead == false)
    }

    @Test("A successful push lets the same sync's pull act normally")
    func successfulPushClearsTheExclusion() async throws {
        let rig = try Rig()
        let pushed = try await seed(rig.store, 1)
        let readElsewhere = try await seed(rig.store, 2)

        try await rig.queue.setRead(pushed, true)
        rig.api.unreadIDsResult = []

        let report = try await rig.engine.sync()

        #expect(report.pushedOperations == 1)
        #expect(report.pendingOperations == 0)
        // Nothing is queued any more, so the absence diff is free to work on the
        // other article.
        #expect(report.markedRead == 1)
        #expect(try await rig.store.article(id: readElsewhere)?.isRead == true)
    }

    @Test("A failed mark-all-as-read isn't undone by the same sync's pull")
    func failedMarkAllReadIsNotRevertedByThePull() async throws {
        let rig = try Rig()
        let first = try await seed(rig.store, 1)
        let second = try await seed(rig.store, 2)
        let third = try await seed(rig.store, 3)

        // The tap clears the list locally and queues one operation. The push
        // 503s, so the server still lists all three as unread — and a
        // `markAllRead` names no ids, so the per-id exclusion set can't cover it.
        // Mapping it to nil left it protecting nothing, and this pull put every
        // article the user just cleared straight back.
        try await rig.queue.markAllRead(in: .all)
        rig.api.markAllAsReadError = GReaderError.httpFailure(status: 503)
        rig.api.unreadIDsResult = [first, second, third]

        let report = try await rig.engine.sync()

        #expect(report.didPushFail)
        #expect(report.pendingOperations == 1)
        #expect(report.markedUnread == 0)
        for id in [first, second, third] {
            #expect(try await rig.store.article(id: id)?.isRead == true)
        }
    }

    @Test("Once the mark-all push lands, cross-device unreads apply again")
    func successfulMarkAllReadRestoresTheUnreadPass() async throws {
        let rig = try Rig()
        let readHere = try await seed(rig.store, 1, isRead: true)
        let cleared = try await seed(rig.store, 2)

        try await rig.queue.markAllRead(in: .all)
        rig.api.unreadIDsResult = [readHere]

        let report = try await rig.engine.sync()

        // The queue drained, so nothing is being protected any more and the
        // one-sync delay the skip costs is over.
        #expect(report.pushedOperations == 1)
        #expect(report.pendingOperations == 0)
        #expect(report.markedUnread == 1)
        #expect(try await rig.store.article(id: readHere)?.isRead == false)
        #expect(try await rig.store.article(id: cleared)?.isRead == true)
    }

    // MARK: - Bounding the pull

    @Test("The ids pull stops at the ceiling and reports truncation")
    func truncationIsSurfaced() async throws {
        let rig = try Rig(maxUnreadIDs: 3)
        rig.api.unreadIDsResult = (1...10).map { Sample.itemID(Int64($0)) }
        rig.api.contentsResult = Dictionary(
            uniqueKeysWithValues: (1...10).map { (Sample.itemID(Int64($0)), Sample.item(id: Sample.itemID(Int64($0)))) }
        )

        let report = try await rig.engine.sync()

        #expect(report.isTruncated)
        #expect(report.serverUnreadCount == 3)
        #expect(rig.api.calls.contains(.allItemIDs(
            stream: StreamID.readingList.rawValue,
            maximum: 3,
            excluding: StreamID.read.rawValue,
            newerThan: nil
        )))
    }

    @Test("Ids the client can't parse are counted into the report")
    func discardedIDsAreReported() async throws {
        // Otherwise an interop mismatch is invisible: the articles just never
        // show up, with nothing anywhere saying why.
        let rig = try Rig()
        let good = Sample.itemID(1)
        rig.api.unreadIDsResult = [good, "not-a-number", ""]
        rig.api.contentsResult = [good: Sample.item(id: good)]

        let report = try await rig.engine.sync()

        #expect(report.discardedIDs == 2)
        #expect(report.serverUnreadCount == 1)
    }

    // THREAT-MODEL I20
    @Test("A truncated pull does not mark anything read by absence")
    func truncationSuppressesTheAbsenceDiff() async throws {
        let rig = try Rig(maxUnreadIDs: 1)
        let inWindow = try await seed(rig.store, 1)
        let beyondWindow = try await seed(rig.store, 2)

        rig.api.unreadIDsResult = [inWindow, beyondWindow]

        let report = try await rig.engine.sync()

        #expect(report.isTruncated)
        // `r=n` means the ids past the ceiling are the *oldest* unread ones.
        // Reading their absence as "read on the server" would quietly mark read
        // everything the user hasn't got to yet.
        #expect(report.markedRead == 0)
        #expect(try await rig.store.article(id: beyondWindow)?.isRead == false)
    }

    // MARK: - Failure

    @Test("A pull that fails part way leaves the store consistent")
    func partialPullLeavesStoreConsistent() async throws {
        let rig = try Rig()
        let ids = (1...150).map { Sample.itemID(Int64($0)) }
        rig.api.unreadIDsResult = ids
        rig.api.contentsResult = Dictionary(
            uniqueKeysWithValues: ids.map { ($0, Sample.item(id: $0)) }
        )
        // The first batch of 100 lands, the second fails.
        rig.api.contentsErrorAfterBatches = 1

        await #expect(throws: GReaderError.httpFailure(status: 503)) {
            _ = try await rig.engine.sync()
        }

        // The saved batch is intact and readable, not half-written; the rest is
        // simply absent and the next sync fetches it.
        let cached = try await rig.store.existingIDs(among: ids)
        #expect(cached.count == 100)
        #expect(try await rig.store.article(id: ids[0])?.title == "Title")
        // Read state was not touched, because reconciliation never ran.
        #expect(try await rig.store.unreadIDs().count == 100)
    }

    @Test("A failed feed-tree call aborts the pull rather than half-applying it")
    func feedTreeFailureAborts() async throws {
        let rig = try Rig()
        rig.api.tagsResult = [Sample.folder("Technology")]
        rig.api.subscriptionsError = GReaderError.httpFailure(status: 500)

        await #expect(throws: GReaderError.httpFailure(status: 500)) {
            _ = try await rig.engine.sync()
        }

        // No ids request was made, so nothing could have been reconciled against
        // a feed list that was never replaced.
        #expect(!rig.api.calls.contains { if case .allItemIDs = $0 { true } else { false } })
    }

    // MARK: - Pruning

    @Test("Sync prunes read articles past retention and leaves unread ones alone")
    func syncPrunesOnReadAt() async throws {
        let rig = try Rig(policy: .oneMonth)

        // Read and long since crawled: goes.
        let oldRead = try await seed(
            rig.store, 1, isRead: true,
            crawled: TestDate.daysAgo(40), published: TestDate.daysAgo(40)
        )
        // Unread and just as old: stays, at any age.
        let oldUnread = try await seed(
            rig.store, 2, crawled: TestDate.daysAgo(40), published: TestDate.daysAgo(40)
        )
        // Read, crawled recently, but the feed dates it a year back. Pruning on
        // `publishedAt` would take it; pruning on `crawledAt` keeps it.
        let recentlyCrawled = try await seed(
            rig.store, 3, isRead: true,
            crawled: TestDate.daysAgo(2), published: TestDate.daysAgo(365)
        )

        rig.api.unreadIDsResult = [oldUnread]

        _ = try await rig.engine.sync(now: TestDate.reference)

        #expect(try await rig.store.article(id: oldRead) == nil)
        #expect(try await rig.store.article(id: oldUnread) != nil)
        #expect(try await rig.store.article(id: recentlyCrawled) != nil)
    }

    // MARK: - Read backfill

    /// Puts a read article on the server that this device has never held.
    private func serveRead(
        _ rig: Rig,
        _ number: Int64,
        crawled: Date
    ) -> String {
        let id = Sample.itemID(number)
        rig.api.readIDsResult.append(id)
        rig.api.contentsResult[id] = Sample.item(id: id, crawled: crawled, isRead: true)
        return id
    }

    @Test("The backfill fetches read articles this device never saw arrive")
    func backfillFetchesServerReadArticles() async throws {
        // Without it, an article is part of the local read history solely
        // because it passed through this device unread first — so the `all` view
        // is empty of everything read before the install.
        let rig = try Rig(policy: .oneMonth)
        let backfilled = serveRead(rig, 1, crawled: TestDate.daysAgo(3))

        let report = try await rig.engine.sync(now: TestDate.reference)

        #expect(try await rig.store.article(id: backfilled)?.isRead == true)
        #expect(report.backfilledArticles == 1)
        #expect(report.backfillFailure == nil)
    }

    @Test("The backfill is bounded by the retention window; the unread pull is not")
    func backfillCarriesOtAndTheUnreadPullDoesNot() async throws {
        // The whole `ot` argument in one assertion. The unread pull owns
        // correctness and must see everything — a bound there misses a newly
        // subscribed feed's back catalogue and anything re-marked unread. The
        // read backfill fills a convenience view, so a bound there costs nothing
        // that matters.
        let rig = try Rig(policy: .oneWeek)

        _ = try await rig.engine.sync(now: TestDate.reference)

        #expect(rig.api.calls.contains(.allItemIDs(
            stream: StreamID.read.rawValue,
            maximum: GReaderClient.maxReadBackfillIDs,
            excluding: nil,
            newerThan: TestDate.daysAgo(7)
        )))
        #expect(rig.api.calls.contains(.allItemIDs(
            stream: StreamID.readingList.rawValue,
            maximum: GReaderClient.maxUnreadIDs,
            excluding: StreamID.read.rawValue,
            newerThan: nil
        )))
    }

    @Test("Always backfills with no date bound at all")
    func alwaysSendsNoOt() async throws {
        let rig = try Rig(policy: .always)

        _ = try await rig.engine.sync(now: TestDate.reference)

        #expect(rig.api.calls.contains(.allItemIDs(
            stream: StreamID.read.rawValue,
            maximum: GReaderClient.maxReadBackfillIDs,
            excluding: nil,
            newerThan: nil
        )))
    }

    @Test("A large unread backlog does not crowd the backfill out of its budget")
    func backfillBudgetIsNotSharedWithUnreadIDs() async throws {
        // Why the backfill asks for the *read* stream rather than `reading-list`
        // unfiltered. There is no `xt` for "exclude unread", so the unfiltered
        // form lists every unread id too — and `r=n` puts the newest first, so
        // they fill the budget before a single read id is reached. The bigger the
        // backlog, the more completely the backfill fails, which is precisely
        // backwards. Three unread against a budget of two, and the read article
        // still has to come back.
        let rig = try Rig(maxReadBackfillIDs: 2, policy: .oneMonth)
        for number in Int64(1)...3 {
            let id = Sample.itemID(number)
            rig.api.unreadIDsResult.append(id)
            rig.api.contentsResult[id] = Sample.item(id: id)
        }
        let backfilled = serveRead(rig, 99, crawled: TestDate.daysAgo(3))

        let report = try await rig.engine.sync(now: TestDate.reference)

        #expect(report.backfilledArticles == 1)
        #expect(try await rig.store.article(id: backfilled)?.isRead == true)
        // And the unfiltered form is never requested, which is the thing that
        // would silently reintroduce the shared budget.
        #expect(!rig.api.calls.contains { call in
            if case .allItemIDs(let stream, _, let excluding, _) = call {
                stream == StreamID.readingList.rawValue && excluding == nil
            } else {
                false
            }
        })
    }

    @Test("Never skips the backfill entirely")
    func neverDoesNotBackfill() async throws {
        // There is nowhere to put the result: the prune at the end of the same
        // sync would delete every one of them.
        let rig = try Rig(policy: .never)
        _ = serveRead(rig, 1, crawled: TestDate.daysAgo(1))

        let report = try await rig.engine.sync(now: TestDate.reference)

        #expect(report.backfilledArticles == 0)
        #expect(!rig.api.calls.contains { call in
            if case .allItemIDs(let stream, _, _, _) = call { stream == StreamID.read.rawValue } else { false }
        })
    }

    @Test("A backfilled article is stamped with its crawl date, not the moment it arrived")
    func backfillStampsTheCrawlDate() async throws {
        // The stamp that keeps backfill and prune on one clock. `.now` here
        // would give every backfilled article a full window from the moment it
        // was fetched — see the oscillation test below for what that costs.
        let rig = try Rig(policy: .oneMonth)
        let crawled = TestDate.daysAgo(9)
        let backfilled = serveRead(rig, 1, crawled: crawled)

        _ = try await rig.engine.sync(now: TestDate.reference)

        #expect(try await rig.store.article(id: backfilled)?.readAt == crawled)
    }

    @Test("A backfilled article outside the window is pruned in the same sync")
    func backfillDoesNotOscillateAgainstPruning() async throws {
        // The failure this guards against is not a wrong article count — it is
        // an infinite loop of work. Stamped `.now`, this article would survive
        // every prune for a month, then age out, then be re-fetched and
        // re-stamped by the next backfill, forever. Stamped with its crawl date
        // it is simply too old, and the prune at the end of this very sync says
        // so. The count is stable across syncs because nothing accumulates.
        let rig = try Rig(policy: .oneWeek)
        let tooOld = serveRead(rig, 1, crawled: TestDate.daysAgo(40))
        let inWindow = serveRead(rig, 2, crawled: TestDate.daysAgo(2))

        _ = try await rig.engine.sync(now: TestDate.reference)
        let afterFirst = try await rig.store.articles(matching: ArticleQuery(readFilter: .all)).count

        _ = try await rig.engine.sync(now: TestDate.reference)
        let afterSecond = try await rig.store.articles(matching: ArticleQuery(readFilter: .all)).count

        #expect(try await rig.store.article(id: tooOld) == nil)
        #expect(try await rig.store.article(id: inWindow) != nil)
        #expect(afterFirst == afterSecond)
    }

    @Test("A second sync re-fetches nothing the backfill already stored")
    func backfillDoesNotRefetch() async throws {
        let rig = try Rig(policy: .oneMonth)
        _ = serveRead(rig, 1, crawled: TestDate.daysAgo(3))

        _ = try await rig.engine.sync(now: TestDate.reference)
        let second = try await rig.engine.sync(now: TestDate.reference)

        #expect(second.backfilledArticles == 0)
        #expect(second.fetchedArticles == 0)
    }

    @Test("A failing backfill is reported but does not fail the sync")
    func backfillFailureIsNotFatal() async throws {
        // It fills a convenience view, and everything correctness depends on has
        // already been committed by the time it runs. A server that rejects `ot`
        // must not cost the user their sync.
        let rig = try Rig(policy: .oneMonth)
        let unread = try await seed(rig.store, 1)
        rig.api.unreadIDsResult = [unread]

        // Fails every ids call, the backfill's included — but the backfill runs
        // after everything that throws, so only it is affected.
        rig.api.itemIDsErrorAfterUnreadPull = GReaderError.httpFailure(status: 400)

        let report = try await rig.engine.sync(now: TestDate.reference)

        #expect(report.backfillFailure != nil)
        #expect(report.backfilledArticles == 0)
        #expect(try await rig.store.article(id: unread) != nil)
    }

    @Test("No pruner means no backfill")
    func noPrunerNoBackfill() async throws {
        // The policy is the window for both, and with no pruner there is no
        // policy. Backfilling into a store nothing prunes would grow without
        // bound and answer to no setting.
        let rig = try Rig()
        _ = serveRead(rig, 1, crawled: TestDate.daysAgo(1))

        let report = try await rig.engine.sync(now: TestDate.reference)

        #expect(report.backfilledArticles == 0)
    }
}
