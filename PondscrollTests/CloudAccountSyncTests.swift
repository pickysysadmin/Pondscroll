//
//  CloudAccountSyncTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import Security
@testable import Pondscroll

/// A shared keychain whose reads and writes can be made to fail, the way a real
/// one does on a locked device.
private nonisolated final class FlakyCredentialStore: CredentialStoring, @unchecked Sendable {

    private let lock = NSLock()
    private var stored: GReaderCredentials?
    private var failing = false

    init(_ credentials: GReaderCredentials? = nil) {
        stored = credentials
    }

    func setFailing(_ value: Bool) {
        lock.withLock { failing = value }
    }

    func load() throws -> GReaderCredentials? {
        try lock.withLock {
            if failing { throw CredentialStoreError.keychain(errSecInteractionNotAllowed) }
            return stored
        }
    }

    func save(_ credentials: GReaderCredentials) throws {
        try lock.withLock {
            if failing { throw CredentialStoreError.keychain(errSecInteractionNotAllowed) }
            stored = credentials
        }
    }

    func clear() throws {
        try lock.withLock {
            if failing { throw CredentialStoreError.keychain(errSecInteractionNotAllowed) }
            stored = nil
        }
    }
}

/// The account and API keys through iCloud Keychain, issue #63.
///
/// Everything here runs on fakes, because the real synced items would land in the
/// developer's own iCloud account. Real propagation between devices is a manual
/// check: `docs/notes/03-iCloudImplementation.md` §6.
@Suite("iCloud account sync", .serialized)
@MainActor
struct CloudAccountSyncTests {

    private static let account = GReaderCredentials(
        serverURL: URL(string: "https://rss.example.com")!,
        username: "eric",
        password: "api-password"
    )

    private static let otherAccount = GReaderCredentials(
        serverURL: URL(string: "https://other.example.com")!,
        username: "someone",
        password: "other-password"
    )

    private struct Rig {
        let environment: AppEnvironment
        let local: InMemoryCredentialStore
        let cloud: FlakyCredentialStore
        let localKeys: InMemoryServiceKeyStore
        let cloudKeys: InMemoryServiceKeyStore
    }

    /// One body for every sync endpoint, as in `AccountRemovalTests`.
    private static func installStub() {
        StubURLProtocol.install { request in
            if request.path.contains("ClientLogin") { return .ok("Auth=stub-token") }
            if request.path.hasSuffix("/token") { return .ok("stub-edit-token") }
            return .ok(#"{"tags": [], "subscriptions": [], "itemRefs": [], "items": []}"#)
        }
    }

    private func makeRig(
        local: GReaderCredentials? = nil,
        cloud: GReaderCredentials? = nil,
        syncOn: Bool = false
    ) -> Rig {
        let suite = "ca.pickysysadmin.Pondscroll.cloudAccountSyncTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if syncOn { defaults.set(true, forKey: CloudBackedSettingsStore.enabledKey) }

        let localStore = InMemoryCredentialStore(local)
        let cloudStore = FlakyCredentialStore(cloud)
        let localKeys = InMemoryServiceKeyStore()
        let cloudKeys = InMemoryServiceKeyStore()
        let environment = AppEnvironment(
            credentialStore: localStore,
            defaults: defaults,
            inMemory: true,
            session: StubURLProtocol.makeSession(),
            cloudSettings: FakeKeyValueStore(),
            cloudCredentials: cloudStore,
            cloudServiceKeys: cloudKeys,
            serviceKeys: localKeys,
            summarizer: FakeSummarizer()
        )
        return Rig(
            environment: environment,
            local: localStore,
            cloud: cloudStore,
            localKeys: localKeys,
            cloudKeys: cloudKeys
        )
    }

    private func seedCache(_ environment: AppEnvironment) async throws {
        try await environment.store.upsert([Sample.item(id: Sample.itemID(1))])
    }

    private func cachedCount(_ environment: AppEnvironment) async throws -> Int {
        try await environment.store.articles(matching: ArticleQuery(readFilter: .all)).count
    }

    // MARK: Turning sync on

    @Test("The first device publishes its account")
    func firstDevicePublishes() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account)

        await rig.environment.setCloudSync(enabled: true)

        #expect(rig.environment.settings.isCloudSyncEnabled)
        #expect(rig.environment.accountConflict == nil)
        #expect(try rig.cloud.load() == Self.account)
    }

    @Test("A new device adopts the account from iCloud without being asked")
    func newDeviceAdopts() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(cloud: Self.account)
        #expect(rig.environment.needsAccount)

        await rig.environment.setCloudSync(enabled: true)

        #expect(rig.environment.accountConflict == nil)
        #expect(rig.environment.credentials == Self.account)
        #expect(!rig.environment.needsAccount)
        // Its own copy too, so losing iCloud doesn't sign it out.
        #expect(try rig.local.load() == Self.account)
    }

    @Test("A different account in iCloud asks, and changes nothing until answered")
    func differentAccountAsks() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.otherAccount)
        try await seedCache(rig.environment)

        await rig.environment.setCloudSync(enabled: true)

        #expect(rig.environment.accountConflict
                == .init(thisDevice: Self.account, iCloud: Self.otherAccount))
        #expect(!rig.environment.settings.isCloudSyncEnabled)
        #expect(rig.environment.credentials == Self.account)
        #expect(try rig.cloud.load() == Self.otherAccount)
        #expect(try await cachedCount(rig.environment) == 1)
    }

    @Test("Choosing iCloud's account replaces this device's and deletes its cache")
    func choosingICloud() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.otherAccount)
        try await seedCache(rig.environment)
        await rig.environment.setCloudSync(enabled: true)
        let conflict = try #require(rig.environment.accountConflict)

        await rig.environment.resolveAccountConflict(conflict, keeping: .iCloud)

        #expect(rig.environment.accountConflict == nil)
        #expect(rig.environment.settings.isCloudSyncEnabled)
        #expect(rig.environment.credentials == Self.otherAccount)
        #expect(try rig.local.load() == Self.otherAccount)
        #expect(try rig.cloud.load() == Self.otherAccount)
        #expect(try await cachedCount(rig.environment) == 0)
    }

    @Test("Keeping this device's account replaces iCloud's and keeps the cache")
    func keepingThisDevice() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.otherAccount)
        try await seedCache(rig.environment)
        await rig.environment.setCloudSync(enabled: true)
        let conflict = try #require(rig.environment.accountConflict)

        await rig.environment.resolveAccountConflict(conflict, keeping: .thisDevice)

        #expect(rig.environment.settings.isCloudSyncEnabled)
        #expect(rig.environment.credentials == Self.account)
        #expect(try rig.cloud.load() == Self.account)
        #expect(try await cachedCount(rig.environment) == 1)
    }

    @Test("Cancelling the question leaves sync off and everything as it was")
    func cancellingLeavesItOff() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.otherAccount)
        await rig.environment.setCloudSync(enabled: true)

        rig.environment.cancelAccountConflict()

        #expect(rig.environment.accountConflict == nil)
        #expect(!rig.environment.settings.isCloudSyncEnabled)
        #expect(rig.environment.credentials == Self.account)
        #expect(try rig.cloud.load() == Self.otherAccount)
    }

    @Test("The same account with a different password takes iCloud's and keeps the cache")
    func samePasswordDifferenceDoesNotAsk() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        var rotated = Self.account
        rotated.password = "rotated"
        let rig = makeRig(local: Self.account, cloud: rotated)
        try await seedCache(rig.environment)

        await rig.environment.setCloudSync(enabled: true)

        #expect(rig.environment.accountConflict == nil)
        #expect(rig.environment.credentials == rotated)
        #expect(try await cachedCount(rig.environment) == 1)
    }

    @Test("If iCloud Keychain can't be reached, sync stays off and says why")
    func keychainFailureLeavesItOff() async {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account)
        rig.cloud.setFailing(true)

        await rig.environment.setCloudSync(enabled: true)

        #expect(!rig.environment.settings.isCloudSyncEnabled)
        #expect(rig.environment.cloudSyncError != nil)
        #expect(rig.environment.credentials == Self.account)
    }

    @Test("Turning sync off keeps this device signed in and leaves iCloud alone")
    func turningOffKeepsEverything() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.account, syncOn: true)

        await rig.environment.setCloudSync(enabled: false)

        #expect(!rig.environment.settings.isCloudSyncEnabled)
        #expect(rig.environment.credentials == Self.account)
        #expect(try rig.local.load() == Self.account)
        #expect(try rig.cloud.load() == Self.account)
    }

    // MARK: Signing in and out

    @Test("Signing in with sync on shares the account")
    func signInShares() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(syncOn: true)

        let failure = await rig.environment.signIn(
            address: "rss.example.com",
            username: "eric",
            password: "api-password"
        )

        #expect(failure == nil)
        #expect(try rig.cloud.load()?.username == "eric")
        #expect(try rig.local.load()?.username == "eric")
    }

    @Test("Signing in with sync off doesn't touch iCloud")
    func signInWithSyncOffStaysLocal() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig()

        _ = await rig.environment.signIn(
            address: "rss.example.com",
            username: "eric",
            password: "api-password"
        )

        #expect(try rig.cloud.load() == nil)
        #expect(try rig.local.load()?.username == "eric")
    }

    @Test("Removing the account with sync on removes it from iCloud")
    func signOutRemovesShared() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.account, syncOn: true)
        #expect(rig.environment.isAccountSharedThroughCloud)

        await rig.environment.signOut()

        #expect(rig.environment.needsAccount)
        #expect(try rig.cloud.load() == nil)
        #expect(try rig.local.load() == nil)
    }

    @Test("Removing the account with sync off leaves other devices' account alone")
    func signOutWithSyncOffKeepsShared() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.account)
        #expect(!rig.environment.isAccountSharedThroughCloud)

        await rig.environment.signOut()

        #expect(rig.environment.needsAccount)
        #expect(try rig.cloud.load() == Self.account)
    }

    // MARK: Following other devices

    @Test("An account that arrives while waiting is adopted")
    func reconcileAdoptsArrival() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(syncOn: true)
        #expect(rig.environment.needsAccount)

        await rig.environment.reconcileCloudAccount()
        #expect(rig.environment.needsAccount)

        try rig.cloud.save(Self.account)
        await rig.environment.reconcileCloudAccount()

        #expect(rig.environment.credentials == Self.account)
        #expect(try rig.local.load() == Self.account)
    }

    @Test("A removal made elsewhere signs this device out and empties its cache")
    func reconcileFollowsRemoval() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, syncOn: true)
        try await seedCache(rig.environment)

        await rig.environment.reconcileCloudAccount()

        #expect(rig.environment.needsAccount)
        #expect(try rig.local.load() == nil)
        #expect(try await cachedCount(rig.environment) == 0)
    }

    @Test("A removal elsewhere sends this device's unsent changes first")
    func reconcilePushesBeforeRemoval() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, syncOn: true)
        try await seedCache(rig.environment)
        try await rig.environment.store.enqueue(
            PendingOperationSnapshot(
                id: UUID(),
                kind: .markRead,
                targetID: Sample.itemID(1),
                streamID: nil,
                beforeTimestamp: nil,
                createdAt: TestDate.reference
            )
        )

        await rig.environment.reconcileCloudAccount()

        #expect(StubURLProtocol.requests.contains { $0.path.contains("edit-tag") })
        #expect(rig.environment.needsAccount)
    }

    @Test("A different account chosen elsewhere replaces this one and its cache")
    func reconcileFollowsAccountChange() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.otherAccount, syncOn: true)
        try await seedCache(rig.environment)

        await rig.environment.reconcileCloudAccount()

        #expect(rig.environment.credentials == Self.otherAccount)
        #expect(try rig.local.load() == Self.otherAccount)
        #expect(try await cachedCount(rig.environment) == 0)
    }

    @Test("A password rotated elsewhere is adopted and keeps the cache")
    func reconcileFollowsRotation() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        var rotated = Self.account
        rotated.password = "rotated"
        let rig = makeRig(local: Self.account, cloud: rotated, syncOn: true)
        try await seedCache(rig.environment)

        await rig.environment.reconcileCloudAccount()

        #expect(rig.environment.credentials == rotated)
        #expect(try await cachedCount(rig.environment) == 1)
    }

    @Test("A failed read, like a locked device, signs nothing out")
    func reconcileIgnoresFailedRead() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, syncOn: true)
        try await seedCache(rig.environment)
        rig.cloud.setFailing(true)

        await rig.environment.reconcileCloudAccount()

        #expect(rig.environment.credentials == Self.account)
        #expect(try await cachedCount(rig.environment) == 1)
    }

    @Test("With sync off, iCloud's account is ignored")
    func reconcileDoesNothingWhenOff() async throws {
        Self.installStub()
        defer { StubURLProtocol.reset() }
        let rig = makeRig(local: Self.account, cloud: Self.otherAccount)

        await rig.environment.reconcileCloudAccount()

        #expect(rig.environment.credentials == Self.account)
    }

    // MARK: Test safety

    @Test("A fake key-value store never brings the real iCloud Keychain with it")
    func fakesNeverReachTheRealKeychain() async {
        let suite = "ca.pickysysadmin.Pondscroll.cloudAccountSyncTests.guard"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(Self.account),
            defaults: defaults,
            inMemory: true,
            session: StubURLProtocol.makeSession(),
            cloudSettings: FakeKeyValueStore(),
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )

        await environment.setCloudSync(enabled: true)

        #expect(environment.settings.isCloudSyncEnabled)
        #expect(!environment.isAccountSharedThroughCloud)
    }

    // MARK: Keychain queries

    // THREAT-MODEL I32
    @Test("A device's own items are never synced and can't leave in a backup")
    func thisDeviceItemsStayPut() {
        let credentials = KeychainCredentialStore()
        #expect(credentials.baseQuery[kSecAttrSynchronizable as String] == nil)
        #expect(credentials.baseQuery[kSecUseDataProtectionKeychain as String] == nil)
        #expect(KeychainScope.thisDevice.accessibility == kSecAttrAccessibleWhenUnlockedThisDeviceOnly)

        let keys = KeychainServiceKeyStore()
        #expect(keys.baseQuery(.fiveFilters)[kSecAttrSynchronizable as String] == nil)
    }

    @Test("Shared items ask for iCloud Keychain, on the keychain macOS syncs")
    func sharedItemsSync() {
        let credentials = KeychainCredentialStore(scope: .iCloud)
        #expect(credentials.baseQuery[kSecAttrSynchronizable as String] as? Bool == true)
        #expect(credentials.baseQuery[kSecUseDataProtectionKeychain as String] as? Bool == true)
        #expect(KeychainScope.iCloud.accessibility == kSecAttrAccessibleWhenUnlocked)

        let keys = KeychainServiceKeyStore(scope: .iCloud)
        #expect(keys.baseQuery(.fiveFilters)[kSecAttrSynchronizable as String] as? Bool == true)
    }
}

/// Service API keys behind the toggle.
@Suite("iCloud service keys")
struct CloudServiceKeyTests {

    private final class Control: CloudSettingsSyncing, @unchecked Sendable {
        var isCloudEnabled: Bool
        init(_ enabled: Bool) { isCloudEnabled = enabled }
        func setCloudEnabled(_ enabled: Bool) { isCloudEnabled = enabled }
        func cloudHasValue(forKey key: String) -> Bool { false }
    }

    private static let host = "ft.example.com"

    private func makeStore(enabled: Bool) -> (CloudBackedServiceKeyStore, InMemoryServiceKeyStore, InMemoryServiceKeyStore, Control) {
        let local = InMemoryServiceKeyStore()
        let cloud = InMemoryServiceKeyStore()
        let control = Control(enabled)
        return (CloudBackedServiceKeyStore(local: local, cloud: cloud, control: control), local, cloud, control)
    }

    @Test("A key saved with sync on goes to both, pin included")
    func savesBoth() throws {
        let (store, local, cloud, _) = makeStore(enabled: true)

        try store.setKey("secret", for: .fiveFilters, host: Self.host)

        #expect(local.entry(for: .fiveFilters) == ServiceKeyEntry(key: "secret", host: Self.host))
        #expect(cloud.entry(for: .fiveFilters) == ServiceKeyEntry(key: "secret", host: Self.host))
    }

    @Test("A key saved with sync off stays on the device")
    func offStaysLocal() throws {
        let (store, local, cloud, _) = makeStore(enabled: false)

        try store.setKey("secret", for: .fiveFilters, host: Self.host)

        #expect(local.hasKey(for: .fiveFilters))
        #expect(!cloud.hasKey(for: .fiveFilters))
    }

    // THREAT-MODEL I31
    @Test("Publishing keeps the pin, so a copy can't be sent to a different host")
    func publishKeepsThePin() throws {
        let (store, local, cloud, _) = makeStore(enabled: false)
        try local.setKey("secret", for: .fiveFilters, host: Self.host)

        try store.publishMissingKeys()

        #expect(cloud.pinnedHost(for: .fiveFilters) == Self.host)
        #expect(cloud.key(for: .fiveFilters, host: "attacker.example.com") == nil)
    }

    @Test("A key already in iCloud isn't overwritten by publishing")
    func publishDoesNotClobber() throws {
        let (store, local, cloud, _) = makeStore(enabled: false)
        try local.setKey("mine", for: .fiveFilters, host: Self.host)
        try cloud.setKey("shared", for: .fiveFilters, host: Self.host)

        try store.publishMissingKeys()

        #expect(cloud.entry(for: .fiveFilters)?.key == "shared")
    }

    @Test("Reads follow the toggle")
    func readsFollowTheToggle() throws {
        let (store, local, cloud, control) = makeStore(enabled: false)
        try local.setKey("mine", for: .fiveFilters, host: Self.host)
        try cloud.setKey("shared", for: .fiveFilters, host: Self.host)

        #expect(store.key(for: .fiveFilters, host: Self.host) == "mine")

        control.setCloudEnabled(true)
        #expect(store.key(for: .fiveFilters, host: Self.host) == "shared")
    }

    @Test("A key removed elsewhere doesn't come back when sync goes off")
    func removalReachesTheLocalCopy() throws {
        let (store, local, _, control) = makeStore(enabled: true)
        try local.setKey("old", for: .fiveFilters, host: Self.host)

        store.refreshLocalCopies()
        control.setCloudEnabled(false)

        #expect(!store.hasKey(for: .fiveFilters))
    }

    @Test("A key replaced elsewhere is what this device keeps")
    func replacementReachesTheLocalCopy() throws {
        let (store, local, cloud, _) = makeStore(enabled: true)
        try local.setKey("old", for: .fiveFilters, host: Self.host)
        try cloud.setKey("new", for: .fiveFilters, host: "new.example.com")

        store.refreshLocalCopies()

        #expect(local.entry(for: .fiveFilters) == ServiceKeyEntry(key: "new", host: "new.example.com"))
    }
}
