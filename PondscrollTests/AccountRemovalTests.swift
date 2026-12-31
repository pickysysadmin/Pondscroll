//
//  AccountRemovalTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// A Keychain stand-in. The real one writes the developer's login keychain, and
/// a test that signed out of it would take the dev account with it.
nonisolated final class InMemoryCredentialStore: CredentialStoring, @unchecked Sendable {

    private let lock = NSLock()
    private var stored: GReaderCredentials?

    init(_ credentials: GReaderCredentials? = nil) {
        stored = credentials
    }

    func load() throws -> GReaderCredentials? {
        lock.withLock { stored }
    }

    func save(_ credentials: GReaderCredentials) throws {
        lock.withLock { stored = credentials }
    }

    func clear() throws {
        lock.withLock { stored = nil }
    }
}

@Suite("Removing an account clears the cache", .serialized)
struct AccountRemovalTests {

    private static let account = GReaderCredentials(
        serverURL: URL(string: "https://rss.example.com")!,
        username: "eric",
        password: "api-password"
    )

    /// Fills a store with one of everything the cache holds.
    private static func seed(_ store: SwiftDataStore) async throws {
        try await store.replaceCategories(from: [Sample.folder("News")])
        try await store.replaceFeeds(from: [
            Sample.subscription(
                id: "feed/2",
                categoryID: StreamID.category("News").rawValue,
                categoryLabel: "News"
            )
        ])
        try await store.upsert([
            Sample.item(id: Sample.itemID(1)),
            Sample.item(id: Sample.itemID(2), isRead: true),
        ])
        try await store.enqueue(
            PendingOperationSnapshot(
                id: UUID(),
                kind: .markRead,
                targetID: Sample.itemID(1),
                streamID: nil,
                beforeTimestamp: nil,
                createdAt: TestDate.reference
            )
        )
    }

    // MARK: Store

    @Test("Deleting everything leaves no articles, feeds, folders or queued work")
    func deleteEverythingEmptiesTheStore() async throws {
        let store = try makeTestStore()
        try await Self.seed(store)
        #expect(try await store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)

        try await store.deleteEverything()

        #expect(try await store.articles(matching: ArticleQuery(readFilter: .all)).isEmpty)
        #expect(try await store.feeds().isEmpty)
        #expect(try await store.categories().isEmpty)
        #expect(try await store.pendingOperations().isEmpty)
    }

    @Test("Unread articles go too — this is not a prune")
    func deleteEverythingIgnoresRetention() async throws {
        // `prune` keeps unread articles at any age, deliberately. Removing an
        // account is the one case where that rule does not apply.
        let store = try makeTestStore()
        try await Self.seed(store)

        try await store.deleteEverything()

        #expect(try await store.unreadIDs().isEmpty)
    }

    @Test("Deleting an empty cache is not an error")
    func deleteEverythingOnAnEmptyStore() async throws {
        let store = try makeTestStore()
        try await store.deleteEverything()
        #expect(try await store.feeds().isEmpty)
    }

    // MARK: Account identity

    @Test("A new password for the same account is not a different account")
    func rotatedPasswordKeepsTheCache() {
        var rotated = Self.account
        rotated.password = "new-api-password"
        #expect(!AppEnvironment.isDifferentAccount(rotated, from: Self.account))
    }

    @Test("Another user on the same server is a different account")
    func differentUsernameIsADifferentAccount() {
        var other = Self.account
        other.username = "someone-else"
        #expect(AppEnvironment.isDifferentAccount(other, from: Self.account))
    }

    @Test("The same user on another server is a different account")
    func differentServerIsADifferentAccount() {
        var other = Self.account
        other.serverURL = URL(string: "https://rss.other.example")!
        #expect(AppEnvironment.isDifferentAccount(other, from: Self.account))
    }

    @Test("Signing in with nothing to compare against is an account change")
    func signingInWithNoExistingCredentialIsAnAccountChange() {
        // The answer that matters after a *sign-out*, where the credential is
        // gone but the cache may not be. Saying "same account" there is what
        // lets one server's articles end up under another server's feed, and
        // the schema cannot tell them apart afterwards. A first launch purges
        // an empty store, which costs nothing.
        #expect(AppEnvironment.isDifferentAccount(Self.account, from: nil))
    }

    /// The tiebreak that keeps a lost Keychain read from costing the cache.
    ///
    /// With no credential in hand the honest answer used to be "different", and
    /// it had to be: the schema cannot tell one account's `feed/2` from
    /// another's. But `credentials` is also nil when the Keychain read at launch
    /// *fails* — a locked device on the first unlock after a reboot — and
    /// re-entering the same account then wiped everything. The stored owner
    /// answers the question the credential no longer can.
    @Test("A matching cache owner means the same account, with no credential in hand")
    func cacheOwnerIdentifiesTheAccountWhenTheCredentialIsGone() {
        let owner = "https://rss.example.com|eric"
        var rotated = Self.account
        rotated.password = "new-api-password"
        #expect(!AppEnvironment.isDifferentAccount(rotated, from: nil, cacheOwner: owner))
    }

    /// Every way the marker can fail to vouch for the candidate is a purge.
    @Test(
        "Anything but a match is still a different account",
        arguments: [
            nil,
            "https://rss.other.example|eric",
            "https://rss.example.com|someone-else",
            "",
            "https://rss.example.com"
        ] as [String?]
    )
    func cacheOwnerFailsClosed(owner: String?) {
        #expect(AppEnvironment.isDifferentAccount(Self.account, from: nil, cacheOwner: owner))
    }

    /// The marker is a tiebreak, not an override: a credential in hand still
    /// decides, so a stale marker cannot talk the app out of a purge it needs.
    @Test("A live credential outranks the stored owner")
    func credentialOutranksCacheOwner() {
        var other = Self.account
        other.serverURL = URL(string: "https://rss.other.example")!
        #expect(
            AppEnvironment.isDifferentAccount(
                other,
                from: Self.account,
                cacheOwner: "https://rss.other.example|eric"
            )
        )
    }

    // THREAT-MODEL I28
    @Test("Signing out stops a sync that is already in flight")
    @MainActor
    func signOutStopsAnInFlightSync() async throws {
        // The running sync holds its own reference to the engine and the store,
        // so nilling them out does not stop it. Left alone it finishes against
        // the removed account's server and writes everything back *after* the
        // purge — cache restored, last-synced stamp and all.
        let gate = FirstRequestGate()
        let payload = Self.everyEmptyPayload
        StubURLProtocol.install { request in
            gate.holdFirst()
            if request.path.contains("ClientLogin") { return .ok("Auth=stub-token") }
            if request.path.hasSuffix("/token") { return .ok("stub-edit-token") }
            return .ok(payload)
        }
        defer { StubURLProtocol.reset() }

        let (environment, defaults) = makeEnvironment(
            credentials: Self.account,
            session: StubURLProtocol.makeSession()
        )
        try await Self.seed(environment.store)

        let refresh = Task { @MainActor in await environment.refresh(userInitiated: false) }
        // Polled rather than waited on: a semaphore here would block the main
        // actor the sync itself needs to get as far as the request.
        try await gate.waitForArrival()

        async let signOut: Void = environment.signOut()
        // Cancellation is cooperative and the sync cannot observe it while it
        // is parked on the transport, so the request has to be let go.
        try await Task.sleep(for: .milliseconds(20))
        gate.release()
        await signOut
        await refresh.value

        #expect(environment.needsAccount)
        #expect(environment.credentials == nil)
        #expect(try await environment.store.feeds().isEmpty)
        #expect(try await environment.store.pendingOperations().isEmpty)
        #expect(environment.sidebar.totalUnread == 0)
        // The tell that the sync wrote back after the purge: an app claiming to
        // have synced an account it no longer has.
        #expect(environment.lastSyncedAt == nil)
        #expect(defaults.object(forKey: "ca.pickysysadmin.Pondscroll.lastSyncedAt") == nil)
    }

    // MARK: Environment

    /// One body for every sync endpoint: each decoder reads the single key it
    /// wants and ignores the rest, so the whole run can be served from here.
    private static let everyEmptyPayload = """
        {"tags": [], "subscriptions": [], "itemRefs": [], "items": []}
        """

    @MainActor
    private func makeEnvironment(
        credentials: GReaderCredentials?,
        session: URLSession = .shared
    ) -> (AppEnvironment, UserDefaults) {
        let suite = "ca.pickysysadmin.Pondscroll.accountRemovalTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(credentials),
            defaults: defaults,
            inMemory: true,
            session: session,
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )
        return (environment, defaults)
    }

    // THREAT-MODEL I28
    @Test("Signing out forgets the account and empties the cache")
    @MainActor
    func signOutClearsEverything() async throws {
        let (environment, defaults) = makeEnvironment(credentials: Self.account)
        try await Self.seed(environment.store)
        await environment.sidebar.load()
        #expect(environment.sidebar.totalUnread == 1)
        #expect(!environment.needsAccount)

        await environment.signOut()

        #expect(environment.needsAccount)
        #expect(environment.credentials == nil)
        #expect(environment.syncEngine == nil)
        #expect(try await environment.store.feeds().isEmpty)
        #expect(try await environment.store.pendingOperations().isEmpty)
        // Pane 1 is looking at the empty cache, not at what it had cached.
        #expect(environment.sidebar.totalUnread == 0)
        #expect(environment.sidebar.categories.isEmpty)
        // A signed-out install has never synced, and says so.
        #expect(environment.lastSyncedAt == nil)
        #expect(defaults.object(forKey: "ca.pickysysadmin.Pondscroll.lastSyncedAt") == nil)
    }

    @Test("Signing out pops the reader")
    @MainActor
    func signOutBumpsTheCacheGeneration() async throws {
        // `RootView` watches this to clear the navigation path: Pane 3 holds a
        // snapshot, so nothing else would tell it the article is gone.
        let (environment, _) = makeEnvironment(credentials: Self.account)
        let before = environment.cacheGeneration

        await environment.signOut()

        #expect(environment.cacheGeneration == before + 1)
    }

    @Test("Signing out a second time is harmless")
    @MainActor
    func signOutIsIdempotent() async throws {
        let (environment, _) = makeEnvironment(credentials: nil)
        await environment.signOut()
        await environment.signOut()
        #expect(environment.needsAccount)
    }

    // THREAT-MODEL I34
    @Test("A test launch does not bind the real service-key store")
    @MainActor
    func testLaunchesStayOutOfTheKeychain() {
        // Built with no store passed in, the way the app itself builds it, so
        // this asserts the fallback rather than the injection. `isHostingTests`
        // is true in this process, and the same branch covers the UI-test
        // launch argument. The service key was the one that was missing it: the
        // real store reads `ca.pickysysadmin.Pondscroll.serviceKey`, which survives an
        // install and is shared by every launch on the device.
        let suite = "ca.pickysysadmin.Pondscroll.keychainGateTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            defaults: defaults,
            inMemory: true,
            summarizer: FakeSummarizer()
        )

        #expect(environment.serviceKeys is EphemeralServiceKeyStore)
    }

    @Test("The service API keys survive — they are not the account's")
    @MainActor
    func signOutKeepsServiceKeys() async throws {
        // A Five Filters key is a subscription to another service entirely, and
        // has nothing to do with which FreshRSS account is signed in.
        let (environment, _) = makeEnvironment(credentials: Self.account)
        try environment.serviceKeys.setKey("secret", for: .fiveFilters, host: "ftr.example.com")

        await environment.signOut()

        #expect(environment.serviceKeys.hasKey(for: .fiveFilters))
    }

    @Test("Settings survive too")
    @MainActor
    func signOutKeepsSettings() async throws {
        // Wiping these would also push the defaults out over iCloud to every
        // other device the user has.
        let (environment, _) = makeEnvironment(credentials: Self.account)
        environment.settings.retentionPolicy = .oneWeek
        environment.settings.theme = .dark

        await environment.signOut()

        #expect(environment.settings.retentionPolicy == .oneWeek)
        #expect(environment.settings.theme == .dark)
    }
}


/// Parks the first request a sync makes until the test lets it go, so a
/// sign-out can be issued with the sync genuinely mid-flight.
///
/// The hold happens on a `URLSession` loader thread, which is why it is a
/// semaphore; the test side polls instead, because blocking the main actor
/// would keep the sync from ever reaching the request.
nonisolated final class FirstRequestGate: @unchecked Sendable {

    private let released = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var claimed = false
    private var arrived = false

    func holdFirst() {
        let isFirst = lock.withLock {
            defer { claimed = true }
            return !claimed
        }
        guard isFirst else { return }
        lock.withLock { arrived = true }
        released.wait()
    }

    /// Fails rather than hanging the run if the sync never gets that far.
    func waitForArrival(timeout: Duration = .seconds(5)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !lock.withLock({ arrived }) {
            guard ContinuousClock.now < deadline else {
                release()
                throw GateTimeout()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func release() { released.signal() }

    struct GateTimeout: Error {}
}
