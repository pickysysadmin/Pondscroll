//
//  ClearCacheTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The proportionate purge — issue #56.
///
/// Before `AppEnvironment.clearCache()` the only way to drop a cached article
/// body was `signOut()`, which also takes the credentials and, more to the
/// point, the unsent read/unread queue. So a user who noticed one broken or
/// hostile-looking body had to remove their account to be rid of it, and paid
/// for it with read state that had never reached the server.
///
/// What the control promises is the end state of remove-and-re-add without the
/// credential dance *and* without that loss: the queue is pushed first, and if
/// it cannot be pushed nothing is deleted at all.
///
/// Driven through the real `AppEnvironment`, `SwiftDataStore` and `SyncEngine`
/// with only HTTP gated, for the reason `AccountRemovalRaceTests` gives: the
/// behaviour under test is the store's and the engine's, so mocking either
/// would prove nothing.
@Suite("Clearing the cache", .serialized)
struct ClearCacheTests {

    private static let account = GReaderCredentials(
        serverURL: URL(string: "https://rss.example.com")!,
        username: "eric",
        password: "api-password"
    )

    /// `nonisolated` for the reason `AccountRemovalRaceTests` gives about its
    /// own: the stub handler is `@Sendable` and runs on a `URLSession` loader
    /// thread, while the suite itself stays on the main actor where
    /// `AppEnvironment` lives.
    private nonisolated static let feedID = "feed/2"
    private nonisolated static let firstItem: Int64 = 1001
    private nonisolated static let secondItem: Int64 = 1002

    // MARK: - The server

    /// One subscription, one folder, two unread articles. Enough that an empty
    /// store and a rebuilt one are told apart by contents rather than by luck.
    private nonisolated static func payload(forPath path: String) -> String {
        if path.hasSuffix("tag/list") {
            return #"{"tags":[{"id":"user/-/label/News","type":"folder"}]}"#
        }
        if path.hasSuffix("subscription/list") {
            return """
                {"subscriptions":[{"id":"\(feedID)","title":"Example Feed",
                 "url":"https://example.com/feed","htmlUrl":"https://example.com",
                 "categories":[{"id":"user/-/label/News","label":"News"}]}]}
                """
        }
        if path.hasSuffix("stream/items/ids") {
            let refs = [firstItem, secondItem].map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
            return #"{"itemRefs":[\#(refs)]}"#
        }
        if path.hasSuffix("stream/items/contents") {
            let items = [firstItem, secondItem].map { id in
                """
                {"id":"\(Sample.itemID(id))","title":"Article \(id)",
                 "published":1700000000,"crawlTimeMsec":"1700000000000",
                 "origin":{"streamId":"\(feedID)"},
                 "categories":["user/-/state/com.google/reading-list"],
                 "summary":{"content":"<p>body</p>"}}
                """
            }.joined(separator: ",")
            return #"{"items":[\#(items)]}"#
        }
        return #"{"tags":[],"subscriptions":[],"itemRefs":[],"items":[],"unreadcounts":[]}"#
    }

    /// Serves the account normally. `editTagFails` is what the abort test needs:
    /// everything else answers, but the one call a queue drain makes comes back
    /// 500 — which is the offline case in the shape the stub can express.
    private nonisolated static func installServer(editTagFails: Bool = false) {
        StubURLProtocol.install { request in
            if request.path.contains("ClientLogin") { return .ok("Auth=stub-token") }
            if request.path.hasSuffix("/token") { return .ok("stub-edit-token") }
            if request.path.contains("edit-tag") || request.path.contains("mark-all-as-read") {
                return editTagFails ? .status(500, "nope") : .ok("OK")
            }
            return .ok(payload(forPath: request.path))
        }
    }

    @MainActor
    private func makeEnvironment() -> (AppEnvironment, UserDefaults) {
        let suite = "ca.pickysysadmin.Pondscroll.clearCacheTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(Self.account),
            defaults: defaults,
            inMemory: true,
            session: StubURLProtocol.makeSession(),
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )
        return (environment, defaults)
    }

    // MARK: - The happy path

    /// The end state remove-and-re-add produces, without removing anything.
    ///
    /// Asserted on contents and on the account together, because either alone
    /// passes for the wrong reason: a store that still holds the *old* rows
    /// looks identical to a rebuilt one at these counts, and a rebuild that
    /// signed the user out would still leave the store full.
    @Test("The cache is emptied and downloaded again, and the account stays")
    @MainActor
    func clearRebuildsFromTheServer() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let (environment, defaults) = makeEnvironment()
        await environment.refresh(userInitiated: false)
        #expect(try await environment.store.feeds().count == 1)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)

        await environment.clearCache()

        #expect(environment.cacheClearState == .finished)
        #expect(!environment.needsAccount)
        #expect(environment.credentials == Self.account)
        let feeds = try await environment.store.feeds()
        #expect(feeds.map(\.title) == ["Example Feed"])
        #expect(try await environment.store.categories().count == 1)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)
        // The rebuild is a real sync, so it stamps one. A clear that left this
        // nil would be a purge that never re-downloaded.
        #expect(environment.lastSyncedAt != nil)
        // Written back after the purge. `purgeCachedData` clears it because its
        // other callers are removing the account; this one is not, and a
        // missing marker makes the next sign-in with these same credentials
        // read as a *different* account and purge what was just rebuilt.
        #expect(
            defaults.string(forKey: "ca.pickysysadmin.Pondscroll.cacheOwner")
                == "https://rss.example.com|eric"
        )
    }

    /// Parity with removing the account, stated rather than assumed.
    ///
    /// `DTOMapping.apply(_:)` deliberately preserves `extractedHTML`,
    /// `aiSummary` and `readingProgress` across a re-sync, so a clear that only
    /// re-ingested bodies would leave all three sitting on the rebuilt rows —
    /// and an extraction is exactly the kind of cached HTML a user clears the
    /// cache to be rid of. The row has to actually go.
    @Test("Extracted full text, summaries and reading position do not survive")
    @MainActor
    func clearDropsDerivedArticleData() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment()
        await environment.refresh(userInitiated: false)

        let id = Sample.itemID(Self.firstItem)
        try await environment.store.setExtractedHTML("<p>extracted</p>", id: id)
        try await environment.store.setAISummary("a summary", id: id)
        try await environment.store.setReadingProgress(0.5, id: id)

        await environment.clearCache()

        let rebuilt = try #require(try await environment.store.article(id: id))
        #expect(rebuilt.extractedHTML == nil)
        #expect(rebuilt.aiSummary == nil)
        #expect(rebuilt.readingProgress == nil)
    }

    // MARK: - The abort

    /// **The decision this control was designed around.**
    ///
    /// `signOut()` discards the pending queue with everything else, and doing
    /// the same here would make "clear the cache" a way to silently lose read
    /// state that never reached the server — the exact complaint issue #56
    /// raises against the all-or-nothing purge. So the drain runs first and a
    /// failure stops the whole thing: the store is untouched and the operation
    /// is still queued, so the user retries when the server is back.
    @Test("A queue that can't be pushed aborts the clear with nothing deleted")
    @MainActor
    func clearAbortsWhenTheQueueCannotBePushed() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment()
        await environment.refresh(userInitiated: false)

        // Queued *after* the sync, so nothing drains it before the clear runs.
        let id = Sample.itemID(Self.firstItem)
        try await environment.queue.setRead(id, true)
        #expect(try await environment.store.pendingOperations().count == 1)

        Self.installServer(editTagFails: true)
        await environment.clearCache()

        guard case .failed(let message) = environment.cacheClearState else {
            Issue.record("expected the clear to fail, got \(environment.cacheClearState)")
            return
        }
        #expect(message.contains("nothing was cleared"))
        // Nothing deleted: the cache and the queue are both exactly as they were.
        #expect(try await environment.store.feeds().count == 1)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)
        #expect(try await environment.store.pendingOperations().count == 1)
        #expect(!environment.needsAccount)
    }

    /// The same drain, succeeding. The change reaches the server *before* the
    /// rows carrying it are deleted, which is the whole reason the push comes
    /// first rather than being skipped as a nicety.
    @Test("A pushable queue is sent to the server and then cleared")
    @MainActor
    func clearPushesTheQueueBeforeDeleting() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment()
        await environment.refresh(userInitiated: false)
        try await environment.queue.setRead(Sample.itemID(Self.firstItem), true)

        await environment.clearCache()

        #expect(environment.cacheClearState == .finished)
        #expect(try await environment.store.pendingOperations().isEmpty)
        let edits = StubURLProtocol.requests.filter { $0.path.contains("edit-tag") }
        #expect(!edits.isEmpty, "the queued read never reached the server")
    }

    // MARK: - No second writer

    /// `clearCache` stops the sync in flight and waits for it, then holds the
    /// store alone until the delete has committed. A pull-to-refresh landing in
    /// that window must not become a second writer against a store being
    /// emptied — `refresh` returns early on `isPurging` rather than joining,
    /// because there is no task to join and the rebuild it wants is already
    /// queued behind the purge.
    @Test("A refresh during the purge does not fight the delete")
    @MainActor
    func refreshDuringThePurgeIsIgnored() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment()
        await environment.refresh(userInitiated: false)

        async let clear: Void = environment.clearCache()
        async let interloper: Void = environment.refresh(userInitiated: true)
        await clear
        await interloper

        // One feed, not two, and two articles, not four: a second writer would
        // have re-ingested on top of the rebuild.
        #expect(try await environment.store.feeds().count == 1)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)
        #expect(environment.cacheClearState == .finished)
    }

    // MARK: - Guards

    /// Nothing to rebuild from, so nothing is destroyed. The button is not
    /// reachable without an account today, but a purge whose only recovery path
    /// is a server it cannot reach must not run on the strength of that.
    @Test("With no account the clear refuses instead of emptying the store")
    @MainActor
    func clearRefusesWithNoAccount() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let suite = "ca.pickysysadmin.Pondscroll.clearCacheTests.noAccount"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(nil),
            defaults: defaults,
            inMemory: true,
            session: StubURLProtocol.makeSession(),
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )

        await environment.clearCache()

        guard case .failed = environment.cacheClearState else {
            Issue.record("expected a refusal, got \(environment.cacheClearState)")
            return
        }
    }
}
