//
//  SyncLiveTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import SwiftData
@testable import Pondscroll

/// A real sync against a real FreshRSS server, into a throwaway in-memory store.
///
/// This is the plan's "temporary debug command that runs a real sync and prints
/// resulting counts", as a test rather than a command — the project has no
/// executable target to hang a command off, and a test runs on both platforms
/// with the credential handling already solved.
///
/// **These runs mutate read state.** Point them at the dev account only; see
/// `docs/DEV_INSTANCE.md`. It is also the App Review account. The mutating test marks one article read and puts it
/// straight back, so the account's shape survives.
@Suite("Sync live integration", .enabled(if: LiveCredentials.current != nil), .serialized)
struct SyncLiveTests {

    private struct Rig {
        let client: GReaderClient
        let store: SwiftDataStore
        let queue: PendingOperationQueue
        let engine: SyncEngine

        /// A policy means a pruner, and a pruner is what turns the read backfill
        /// on — the two share the one window. Nil keeps the plain unread-only
        /// sync the older tests here assert against.
        init(policy: RetentionPolicy? = nil) throws {
            let credentials = try #require(LiveCredentials.current)
            // A local binding, not `self.store`: the closure below would
            // otherwise capture `self` before `engine` is initialized.
            let store = SwiftDataStore(modelContainer: try PondscrollSchema.container(inMemory: true))

            client = try GReaderClient(credentials: credentials)
            self.store = store
            queue = PendingOperationQueue(articles: store, operations: store)
            engine = SyncEngine(
                api: client,
                articles: store,
                feeds: store,
                queue: queue,
                pruner: policy.map { CachePruner(articles: store, policy: $0) }
            )
        }
    }

    @Test("A full sync populates the cache and the counts agree")
    func fullSyncAgainstDevInstance() async throws {
        let rig = try Rig()

        let report = try await rig.engine.sync()
        let counts = try await rig.store.unreadCounts()
        let feeds = try await rig.store.feeds()
        let categories = try await rig.store.categories()

        print("""
            — Pondscroll live sync —
            categories:      \(categories.count)
            feeds:           \(feeds.count)
            server unread:   \(report.serverUnreadCount)\(report.isTruncated ? " (truncated)" : "")
            bodies fetched:  \(report.fetchedArticles)
            marked read:     \(report.markedRead)
            marked unread:   \(report.markedUnread)
            local unread:    \(counts.total)
            per feed:        \(counts.byFeed)
            per category:    \(counts.byCategory)
            """)

        #expect(!categories.isEmpty)
        #expect(!feeds.isEmpty)
        #expect(!report.didPushFail)
        // A first sync into an empty store fetches a body for every unread id,
        // and every one of them is then unread locally. If these disagree the
        // diff or the id normalization is wrong.
        #expect(report.fetchedArticles == report.serverUnreadCount)
        #expect(counts.total == report.serverUnreadCount)
        #expect(report.markedRead == 0)
        #expect(report.markedUnread == 0)

        // Every cached article belongs to a feed the sidebar can reach.
        let feedIDs = Set(feeds.map(\.id))
        let articles = try await rig.store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(articles.allSatisfy { feedIDs.contains($0.feedID) })
    }

    @Test("A queued mark round-trips to the server and back")
    func markReadRoundTrips() async throws {
        let rig = try Rig()
        try await rig.engine.sync()

        let unread = try await rig.store.articles(matching: ArticleQuery())
        let article = try #require(unread.first, "The dev account has no unread articles.")

        // Mark read locally, push it, and confirm the server agrees by way of a
        // second sync into a *fresh* store — which can only learn the state from
        // the server.
        try await rig.queue.setRead(article.id, true)
        let push = try await rig.engine.sync()
        #expect(push.pushedOperations == 1)
        #expect(!push.didPushFail)

        let verifier = try Rig()
        try await verifier.engine.sync()
        // A fresh store only ever learns read state from the server, so the
        // article being absent from its unread set is the server's own answer.
        #expect(!(try await verifier.store.unreadIDs()).contains(article.id))

        // Put it back, so the account looks the same as it did before the run.
        try await rig.queue.setRead(article.id, false)
        let restore = try await rig.engine.sync()
        #expect(restore.pushedOperations == 1)
        #expect(!restore.didPushFail)

        let after = try Rig()
        try await after.engine.sync()
        #expect(try await after.store.article(id: article.id)?.isRead == false)
    }

    // MARK: - Read backfill

    @Test("The read backfill brings back articles the unread pull never sees")
    func backfillAgainstDevInstance() async throws {
        // The question a mock cannot answer: does a real FreshRSS server honour
        // `ot` on `stream/items/ids`, and does it return read items when nothing
        // is excluded? Both are load-bearing — a server that ignored `ot` would
        // hand over its whole history, and one that returned only unread items
        // would leave the `all` view exactly as empty as before.
        let plain = try Rig()
        try await plain.engine.sync()
        let unreadOnly = try await plain.store.articles(matching: ArticleQuery(readFilter: .all))

        let backfilling = try Rig(policy: .oneMonth)
        let report = try await backfilling.engine.sync()
        let withBackfill = try await backfilling.store.articles(matching: ArticleQuery(readFilter: .all))

        print("""
            — Pondscroll live read backfill —
            unread-only cache:  \(unreadOnly.count)
            with backfill:      \(withBackfill.count)
            backfilled bodies:  \(report.backfilledArticles)
            backfill failure:   \(report.backfillFailure ?? "none")
            """)

        #expect(report.backfillFailure == nil, "The server rejected the ot-bounded read pull.")
        // The backfill can only add. If this ever goes the other way the prune is
        // eating articles the same sync just fetched.
        #expect(withBackfill.count >= unreadOnly.count)

        // Every backfilled article is read, and none of them is stamped `.now` —
        // the guard against the oscillation the unit tests model. A crawl date is
        // by definition not in the future and, for the dev account, not today.
        let read = withBackfill.filter(\.isRead)
        #expect(read.allSatisfy { $0.readAt != nil })
        #expect(read.allSatisfy { ($0.readAt ?? .distantFuture) <= Date.now })
    }

    @Test("A read article reaches a fresh store only by way of the backfill")
    func backfillRecoversAReadArticle() async throws {
        // The test the dev account's shape makes necessary. Its read set is
        // empty, so the backfill above returns nothing and proves only that the
        // server tolerates `ot` — not that it answers with read items. This makes
        // one read article and then goes looking for it from a store that has
        // never seen it.
        let source = try Rig()
        try await source.engine.sync()
        let article = try #require(
            try await source.store.articles(matching: ArticleQuery()).first,
            "The dev account has no unread articles."
        )

        try await source.queue.setRead(article.id, true)
        #expect(try await source.engine.sync().pushedOperations == 1)

        // Whatever happens below, the account goes back as it was — and the
        // restore is *awaited*. `defer` can't await, and spawning a detached
        // `Task` from one races the test process's own exit: the run that
        // happened to win says nothing about the next one, and the cost of
        // losing is an article left read on the dev account.
        do {
            try await verifyBackfillRecovers(article, using: source)
        } catch {
            try await restoreUnread(article, using: source)
            throw error
        }
        try await restoreUnread(article, using: source)
    }

    private func restoreUnread(_ article: ArticleSnapshot, using rig: Rig) async throws {
        try await rig.queue.setRead(article.id, false)
        _ = try await rig.engine.sync()
    }

    private func verifyBackfillRecovers(_ article: ArticleSnapshot, using source: Rig) async throws {
        // No policy, so no backfill: the unread pull excludes read items and this
        // store has no other way to hear about one. Absence here is what makes
        // the presence below meaningful.
        let withoutBackfill = try Rig()
        try await withoutBackfill.engine.sync()
        #expect(try await withoutBackfill.store.article(id: article.id) == nil)

        // `always`, so the pull carries no `ot` at all and the only question left
        // is whether the server returns read items when nothing is excluded.
        let withBackfill = try Rig(policy: .always)
        let report = try await withBackfill.engine.sync()
        let recovered = try await withBackfill.store.article(id: article.id)

        print("""
            — Pondscroll live backfill recovery —
            article:            \(article.id)
            crawled:            \(article.crawledAt)
            recovered:          \(recovered != nil)
            read on arrival:    \(recovered?.isRead.description ?? "n/a")
            stamped readAt:     \(recovered?.readAt?.description ?? "nil")
            backfilled bodies:  \(report.backfilledArticles)
            """)

        #expect(report.backfillFailure == nil)
        #expect(recovered != nil, "The server did not return read items on an unfiltered pull.")
        #expect(recovered?.isRead == true)
        // The crawl date, not the moment it arrived — the stamp the whole
        // backfill/prune truce rests on.
        #expect(recovered?.readAt == article.crawledAt)
    }

    @Test("A second sync with the backfill on settles instead of churning")
    func backfillConvergesAgainstDevInstance() async throws {
        // The oscillation test, against a real server rather than a fixture.
        // Stamped `.now`, backfilled articles would age out and be re-fetched
        // forever; stamped with the crawl date they stay put and the second sync
        // has nothing left to do.
        let rig = try Rig(policy: .oneMonth)

        let first = try await rig.engine.sync()
        let afterFirst = try await rig.store.articles(matching: ArticleQuery(readFilter: .all)).count

        let second = try await rig.engine.sync()
        let afterSecond = try await rig.store.articles(matching: ArticleQuery(readFilter: .all)).count

        print("""
            — Pondscroll live backfill convergence —
            first pass:   \(afterFirst) cached, \(first.backfilledArticles) backfilled
            second pass:  \(afterSecond) cached, \(second.backfilledArticles) backfilled
            """)

        #expect(second.backfillFailure == nil)
        #expect(afterFirst == afterSecond)
        // Nothing to re-fetch: the first pass already stored everything inside
        // the window, and none of it aged out in between.
        #expect(second.backfilledArticles == 0)
        #expect(second.fetchedArticles == 0)
    }
}
