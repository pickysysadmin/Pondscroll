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
/// `docs/DEV_INSTANCE.md`. The mutating test marks one article read and puts it
/// straight back, so the account's shape survives.
@Suite("Sync live integration", .enabled(if: LiveCredentials.current != nil), .serialized)
struct SyncLiveTests {

    private struct Rig {
        let client: GReaderClient
        let store: SwiftDataStore
        let queue: PendingOperationQueue
        let engine: SyncEngine

        init() throws {
            let credentials = try #require(LiveCredentials.current)
            client = try GReaderClient(credentials: credentials)
            store = SwiftDataStore(modelContainer: try PondscrollSchema.container(inMemory: true))
            queue = PendingOperationQueue(articles: store, operations: store)
            engine = SyncEngine(api: client, articles: store, feeds: store, queue: queue)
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
}
