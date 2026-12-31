//
//  AccountRemovalRaceTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Removing an account while the app is still talking to it.
///
/// **The gap this closes.** `AccountRemovalTests` covers the quiescent app
/// thoroughly, and `signOutStopsAnInFlightSync` already parks a sync on the
/// transport and proves the purge holds. What none of it covers is the second
/// half of finding #43, which is where the data actually went:
///
///     signOut()  ->  sign in to a *different* server  ->  the caches merge
///
/// `isDifferentAccount(_:from: nil)` is unit-tested and returns `true`, so the
/// purge is armed. That is one of the two defects. The other is that the store
/// has no account scoping at all — `SwiftDataStore.swift:255-258` says so
/// outright, "nothing in the schema can tell one account's `feed/2` from
/// another's" — and FreshRSS numbers subscriptions from 1 on every install, so
/// a colliding id is the *common* case rather than a contrived one. A
/// colliding feed takes `feed.apply(dto, sortIndex:)`, which retitles it in
/// place and keeps its articles; only feeds the new account does *not* have get
/// deleted. So the removed account's articles end up under the new account's
/// feed name, with the new account's server unable to correct them.
///
/// Every test here therefore drives the real `AppEnvironment`, `SwiftDataStore`
/// and `SyncEngine`, with only the HTTP transport gated — the same shape the
/// audit reproduced it in. A test against a mocked store would prove nothing:
/// the merge *is* the store's behaviour.
@Suite("Removing an account with a sync in flight", .serialized)
struct AccountRemovalRaceTests {

    // MARK: - The two accounts

    private static let accountA = GReaderCredentials(
        serverURL: URL(string: "https://a.example.com")!,
        username: "eric",
        password: "api-password"
    )

    private static let serverB = "https://b.example.com"

    /// Both accounts call their first subscription `feed/2` — which is not a
    /// coincidence anyone had to arrange. FreshRSS assigns ids from 1 per
    /// install, so two unrelated servers collide on the low numbers as a matter
    /// of course, and the schema cannot tell them apart afterwards.
    private nonisolated static let collidingFeedID = "feed/2"

    /// What each server answers. One body per endpoint, keyed off the host, so
    /// a single handler can serve both accounts through one stub.
    /// `nonisolated` because the stub handler is `@Sendable` and runs on a
    /// `URLSession` loader thread; the suite itself stays on the main actor,
    /// which is where `AppEnvironment` lives.
    private nonisolated static func payload(forHost host: String?, path: String) -> String {
        let isB = host == "b.example.com"
        let name = isB ? "B" : "A"
        if path.hasSuffix("tag/list") {
            return #"{"tags":[{"id":"user/-/label/\#(name) folder","type":"folder"}]}"#
        }
        if path.hasSuffix("subscription/list") {
            return """
                {"subscriptions":[{"id":"\(collidingFeedID)","title":"Account \(name) Feed",
                 "url":"https://\(name.lowercased()).example.com/feed",
                 "htmlUrl":"https://\(name.lowercased()).example.com",
                 "categories":[{"id":"user/-/label/\(name) folder","label":"\(name) folder"}]}]}
                """
        }
        if path.hasSuffix("stream/items/ids") {
            let ids = isB ? ["3001"] : ["1001", "1002"]
            let refs = ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
            return #"{"itemRefs":[\#(refs)]}"#
        }
        if path.hasSuffix("stream/items/contents") {
            let items = (isB ? [3001] : [1001, 1002]).map { id in
                """
                {"id":"\(Sample.itemID(Int64(id)))","title":"\(name) article \(id)",
                 "published":1700000000,"crawlTimeMsec":"1700000000000",
                 "origin":{"streamId":"\(collidingFeedID)"},
                 "categories":["user/-/state/com.google/reading-list"],
                 "summary":{"content":"<p>body</p>"}}
                """
            }.joined(separator: ",")
            return #"{"items":[\#(items)]}"#
        }
        return #"{"tags":[],"subscriptions":[],"itemRefs":[],"items":[],"unreadcounts":[]}"#
    }

    /// Serves both servers, and parks the *first* request of whichever sync
    /// arrives first until the test lets it go.
    private nonisolated static func installBothServers(gatedBy gate: FirstRequestGate) {
        StubURLProtocol.install { request in
            if request.path.contains("ClientLogin") { return .ok("Auth=stub-token") }
            if request.path.hasSuffix("/token") { return .ok("stub-edit-token") }
            // Held here rather than at login, so the sync is parked with a
            // valid session and real work still to do — which is the state the
            // finding describes.
            gate.holdFirst()
            return .ok(payload(forHost: request.url.host(), path: request.path))
        }
    }

    @MainActor
    private func makeEnvironment(
        credentials: GReaderCredentials?
    ) -> (AppEnvironment, UserDefaults) {
        let suite = "ca.pickysysadmin.Pondscroll.accountRemovalRaceTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(credentials),
            defaults: defaults,
            inMemory: true,
            session: StubURLProtocol.makeSession(),
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )
        return (environment, defaults)
    }

    // MARK: - The purge holds at both moments

    /// **Two assertion points, because #43 had two.**
    ///
    /// `signOut()` returning with an empty store was never in doubt —
    /// `purgeCachedData` genuinely empties it, and the audit measured
    /// `feeds=0 articles=0` at exactly that instant. The defect was entirely in
    /// what happened *next*: the parked sync held its own strong reference to
    /// the engine and the store, so nilling the properties did not stop it, and
    /// it finished normally against the removed account's server and wrote
    /// everything back — `lastSyncedAt` included, so the app then claimed to
    /// have synced an account it no longer had.
    ///
    /// A test that asserts only at the first moment reproduces the reassuring
    /// half of the bug.
    @Test("The store is empty when signOut returns, and still empty after the sync is let go")
    @MainActor
    func theStoreStaysEmptyOnBothSidesOfTheGate() async throws {
        let gate = FirstRequestGate()
        Self.installBothServers(gatedBy: gate)
        defer { StubURLProtocol.reset() }

        let (environment, defaults) = makeEnvironment(credentials: Self.accountA)
        let refresh = Task { @MainActor in await environment.refresh(userInitiated: false) }
        try await gate.waitForArrival()

        async let signOut: Void = environment.signOut()
        // Cancellation is cooperative and the sync cannot observe it while it
        // is parked on the transport, so the request has to be let go — after
        // the sign-out has had a chance to run its purge.
        try await Task.sleep(for: .milliseconds(20))

        // Moment one: the purge has run and the sync has not been released.
        #expect(try await environment.store.feeds().isEmpty)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).isEmpty)

        gate.release()
        await signOut
        await refresh.value

        // Moment two: the parked sync has finished whatever it was going to do.
        #expect(environment.needsAccount)
        #expect(environment.credentials == nil)
        #expect(try await environment.store.feeds().isEmpty, "the sync wrote back after the purge")
        #expect(try await environment.store.categories().isEmpty)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).isEmpty)
        #expect(try await environment.store.pendingOperations().isEmpty)
        #expect(environment.sidebar.totalUnread == 0)
        // The tell the audit named: an app claiming to have synced an account
        // it no longer has.
        #expect(environment.lastSyncedAt == nil)
        #expect(defaults.object(forKey: "ca.pickysysadmin.Pondscroll.lastSyncedAt") == nil)
    }

    // MARK: - The merge

    /// **The test #43 was actually about.**
    ///
    /// The full sequence from the finding, in one test: signed into A with a
    /// sync in flight, remove the account, sign into B while A's sync is still
    /// parked, then let it go. The reproduction the audit recorded ends with
    ///
    ///     after-B: feeds=["Account B Feed"] articleCount=3
    ///       ["B article", "A article", "A article"]
    ///
    /// — one feed, named by B, holding two of A's articles, permanently, with
    /// no way for B's server to correct them because as far as it is concerned
    /// they do not exist. Article bodies, extracted full text, AI summaries and
    /// reading positions all survive a deletion that reported success.
    ///
    /// So the assertion is on the *contents*, not on a count. A count of three
    /// is also what a correct sync of a three-article account looks like.
    // THREAT-MODEL I28
    @Test("Signing in to another server after a removal does not merge the caches")
    @MainActor
    func signingInToAnotherServerDoesNotMerge() async throws {
        defer { StubURLProtocol.reset() }

        // 1. A full, ordinary sync of account A first, ungated. This is what
        //    makes the rest of the test mean something: A's feed and articles
        //    are provably in the store before anything is removed, so a green
        //    result at the end cannot be "the sync never wrote anything".
        let open = FirstRequestGate()
        open.release()
        Self.installBothServers(gatedBy: open)

        let (environment, _) = makeEnvironment(credentials: Self.accountA)
        await environment.refresh(userInitiated: false)

        let seeded = try await environment.store.feeds()
        #expect(seeded.first?.title == "Account A Feed")
        #expect(seeded.first?.id == Self.collidingFeedID)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)

        // 2. A second sync, parked mid-flight on the transport — the
        //    pull-to-refresh or the launch sync in the finding's sequence.
        let gate = FirstRequestGate()
        Self.installBothServers(gatedBy: gate)
        let parked = Task { @MainActor in await environment.refresh(userInitiated: false) }
        try await gate.waitForArrival()

        // 3. Remove the account while it is parked. The sheet appears, and the
        //    store is empty at the instant this returns.
        async let signOut: Void = environment.signOut()
        try await Task.sleep(for: .milliseconds(20))
        gate.release()
        await signOut
        await parked.value
        #expect(environment.needsAccount)
        #expect(try await environment.store.feeds().isEmpty, "the parked sync wrote A back")

        // 4. Sign in to a different server. This is where `isDifferentAccount`
        //    has to say *different* against a nil existing credential — the
        //    state a sign-out leaves — or no purge runs at all.
        let failure = await environment.signIn(
            address: Self.serverB,
            username: "eric",
            password: "api-password"
        )
        #expect(failure == nil, "sign-in failed: \(failure ?? "")")

        // 5. What B's cache holds. One feed, B's name — and nothing of A's,
        //    even though both servers call that feed `feed/2` and a colliding
        //    id takes the update-in-place branch that keeps its articles.
        let feeds = try await environment.store.feeds()
        #expect(feeds.count == 1)
        #expect(feeds.first?.title == "Account B Feed")
        #expect(feeds.first?.id == Self.collidingFeedID)

        let articles = try await environment.store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(articles.count == 1, "A's articles survived under B's feed")
        #expect(articles.allSatisfy { $0.title.hasPrefix("B article") })
        #expect(!articles.contains { $0.title.hasPrefix("A article") })

        // And the folder came from B too — a category is keyed by its label, so
        // A's would have sat alongside rather than colliding, and been the more
        // visible half of the same residue.
        let categories = try await environment.store.categories()
        #expect(categories.count == 1)
        #expect(categories.first?.id == StreamID.category("B folder").rawValue)
    }

    /// The same sequence with no race at all: sign out cleanly, then sign in to
    /// another server. This is the plain `isDifferentAccount(_:from: nil)` path
    /// end to end rather than as a unit, and it is the control that says the
    /// test above is measuring the race rather than the purge.
    @Test("A quiet sign-out and a new server also leaves nothing behind")
    @MainActor
    func signingInToAnotherServerAfterAQuietRemoval() async throws {
        let gate = FirstRequestGate()
        gate.release()  // nothing is parked; the sync runs straight through
        Self.installBothServers(gatedBy: gate)
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment(credentials: Self.accountA)
        await environment.refresh(userInitiated: false)
        #expect(try await environment.store.feeds().count == 1)
        #expect(try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)

        await environment.signOut()
        let failure = await environment.signIn(
            address: Self.serverB,
            username: "eric",
            password: "api-password"
        )
        #expect(failure == nil, "sign-in failed: \(failure ?? "")")

        let articles = try await environment.store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(articles.count == 1)
        #expect(articles.allSatisfy { $0.title.hasPrefix("B article") })
    }

    /// Signing back in to the *same* account keeps the cache, which is the
    /// other side of the rule and the reason it cannot simply purge always.
    /// Re-downloading a whole account because a password rotated would be a
    /// real cost paid for nothing — those are the same articles on the same
    /// server.
    @Test("Signing back in to the same account keeps its articles")
    @MainActor
    func signingBackInToTheSameAccountKeepsTheCache() async throws {
        let gate = FirstRequestGate()
        gate.release()
        Self.installBothServers(gatedBy: gate)
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment(credentials: Self.accountA)
        await environment.refresh(userInitiated: false)
        let before = try await environment.store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(before.count == 2)

        // A rotated API password for the same server and user.
        let failure = await environment.signIn(
            address: "https://a.example.com",
            username: "eric",
            password: "rotated-api-password"
        )
        #expect(failure == nil, "sign-in failed: \(failure ?? "")")

        let after = try await environment.store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(after.count == 2)
        #expect(Set(after.map(\.id)) == Set(before.map(\.id)))
    }

    // MARK: - Two writers

    /// `refresh` had no re-entrancy guard, so two pull-to-refreshes ran two
    /// interleaved writers against one store. The finding folded this in with
    /// the sign-out fix because both need the same thing: one handle on the
    /// running sync.
    ///
    /// The assertion is on the cache being coherent afterwards rather than on
    /// how many requests were made — the engine is free to coalesce, skip or
    /// serialise, and only the outcome is the contract.
    @Test("Two refreshes at once leave one coherent cache")
    @MainActor
    func concurrentRefreshesDoNotDoubleWrite() async throws {
        let gate = FirstRequestGate()
        gate.release()
        Self.installBothServers(gatedBy: gate)
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment(credentials: Self.accountA)

        async let first: Void = environment.refresh(userInitiated: true)
        async let second: Void = environment.refresh(userInitiated: true)
        _ = await (first, second)

        // One feed, not two rows for one id; two articles, not four.
        #expect(try await environment.store.feeds().count == 1)
        let articles = try await environment.store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(articles.count == 2)
        #expect(Set(articles.map(\.id)).count == articles.count)
    }

    /// The same guarantee on the *other* path that purges.
    ///
    /// `signOut` drops `syncEngine` before `purgeCachedData()`, which is what
    /// makes a refresh landing mid-purge harmless — `sync()` bails on the nil
    /// engine. `signIn`'s different-account branch did not, and it purges with
    /// four suspension points while `stopSync` has just cleared `syncTask`, so a
    /// refresh arriving in that window built a *fresh* sync on the engine still
    /// bound to account A and wrote its articles back after the delete.
    ///
    /// The closing `refresh(userInitiated:)` then joined that task rather than
    /// syncing B, so nothing overwrote it: the app ended up signed in to B
    /// showing A's whole cache, under A's feed name, with B's article never
    /// fetched at all. Both halves are asserted here, because either one alone
    /// leaves the other reachable.
    @Test("A refresh landing inside signIn's purge cannot resurrect the old account")
    @MainActor
    func aRefreshInsideSignInsPurgeDoesNotResurrectTheCache() async throws {
        let gate = FirstRequestGate()
        gate.release()
        Self.installBothServers(gatedBy: gate)
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment(credentials: Self.accountA)
        await environment.refresh(userInitiated: false)
        #expect(try await environment.store.feeds().count == 1)

        // Polls the environment while `signIn` is suspended, and the first time
        // it sees the window — store emptied, engine still account A's — does
        // what the macOS refresh button would do from exactly that state.
        let sawWindow = WindowWatcher()
        let watcher = Task { @MainActor in
            for _ in 0..<400 {
                let feeds = (try? await environment.store.feeds().count) ?? -1
                let open = feeds == 0
                    && environment.syncEngine != nil
                    && environment.credentials?.serverURL.host() == "a.example.com"
                if open {
                    sawWindow.record()
                    await environment.refresh(userInitiated: false)
                    return
                }
                await Task.yield()
            }
        }

        let failure = await environment.signIn(
            address: Self.serverB,
            username: "eric",
            password: "api-password"
        )
        watcher.cancel()
        _ = await watcher.value

        #expect(failure == nil, "sign-in failed: \(failure ?? "")")
        // The window itself, asserted directly rather than only through its
        // consequence: a refresh cannot start a sync on the outgoing engine
        // because there is no longer one to start it on.
        #expect(!sawWindow.happened, "the purge ran with the outgoing engine still live")

        // And the cache the user is left with is account B's alone.
        #expect(environment.credentials?.serverURL.host() == "b.example.com")
        let articles = try await environment.store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(Set(articles.map(\.title)) == ["B article 3001"])
        let feeds = try await environment.store.feeds()
        #expect(feeds.count == 1)
        #expect(feeds.first?.title == "Account B Feed")
    }

    /// One bit, but it is written on the main actor from inside a `Task` and
    /// read after it, and a plain `var` capture would not say so.
    @MainActor
    final class WindowWatcher {
        private(set) var happened = false
        func record() { happened = true }
    }

    /// And a removal landing between two refreshes must not be undone by the
    /// second one either. The window the finding describes is the *transport*,
    /// but a second writer starting after the purge is the same failure with a
    /// shorter fuse.
    @Test("A refresh issued around a sign-out cannot resurrect the cache")
    @MainActor
    func aRefreshAroundASignOutDoesNotResurrectTheCache() async throws {
        let gate = FirstRequestGate()
        Self.installBothServers(gatedBy: gate)
        defer { StubURLProtocol.reset() }

        let (environment, _) = makeEnvironment(credentials: Self.accountA)
        let parked = Task { @MainActor in await environment.refresh(userInitiated: false) }
        try await gate.waitForArrival()

        async let signOut: Void = environment.signOut()
        try await Task.sleep(for: .milliseconds(20))
        gate.release()
        await signOut
        await parked.value

        // A second refresh after the account is gone has nothing to sync with
        // and must not invent one.
        await environment.refresh(userInitiated: true)

        #expect(environment.needsAccount)
        #expect(environment.syncEngine == nil)
        #expect(try await environment.store.feeds().isEmpty)
        #expect(environment.lastSyncedAt == nil)
    }
}
