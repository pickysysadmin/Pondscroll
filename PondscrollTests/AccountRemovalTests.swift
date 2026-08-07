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

@Suite("Removing an account clears the cache")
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

    @Test("The first sign-in has no cache to clear")
    func firstSignInIsNotAnAccountChange() {
        #expect(!AppEnvironment.isDifferentAccount(Self.account, from: nil))
    }

    // MARK: Environment

    @MainActor
    private func makeEnvironment(
        credentials: GReaderCredentials?
    ) -> (AppEnvironment, UserDefaults) {
        let suite = "ca.fizi.Pondscroll.accountRemovalTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(credentials),
            defaults: defaults,
            inMemory: true,
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )
        return (environment, defaults)
    }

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
        #expect(defaults.object(forKey: "ca.fizi.Pondscroll.lastSyncedAt") == nil)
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

    @Test("The service API keys survive — they are not the account's")
    @MainActor
    func signOutKeepsServiceKeys() async throws {
        // A Five Filters key is a subscription to another service entirely, and
        // has nothing to do with which FreshRSS account is signed in.
        let (environment, _) = makeEnvironment(credentials: Self.account)
        try environment.serviceKeys.setKey("secret", for: .fiveFilters)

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
