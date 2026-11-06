//
//  ReducedResourceUsageTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Holding back optional work when the system asks — issue #77.
///
/// The signal itself, SwiftUI's `systemPrefersReducedResourceUsage`, can't be
/// raised by hand, so these set the property `RootView` feeds it into and call
/// the catch-up `RootView` runs on returning to the foreground. Real environment, store and queue with only HTTP
/// gated, for the reason `ClearCacheTests` gives.
@Suite("Reduced resource usage", .serialized)
struct ReducedResourceUsageTests {

    private static let account = GReaderCredentials(
        serverURL: URL(string: "https://rss.example.com")!,
        username: "eric",
        password: "api-password"
    )

    private nonisolated static let feedID = "feed/2"
    private nonisolated static let firstItem: Int64 = 1001

    // MARK: - The server

    private nonisolated static func payload(forPath path: String) -> String {
        if path.hasSuffix("subscription/list") {
            return """
                {"subscriptions":[{"id":"\(feedID)","title":"Example Feed",
                 "url":"https://example.com/feed","htmlUrl":"https://example.com",
                 "categories":[]}]}
                """
        }
        if path.hasSuffix("stream/items/ids") {
            return #"{"itemRefs":[{"id":"\#(firstItem)"}]}"#
        }
        if path.hasSuffix("stream/items/contents") {
            return """
                {"items":[{"id":"\(Sample.itemID(firstItem))","title":"Article",
                 "published":1700000000,"crawlTimeMsec":"1700000000000",
                 "origin":{"streamId":"\(feedID)"},
                 "categories":["user/-/state/com.google/reading-list"],
                 "summary":{"content":"<p>body</p>"}}]}
                """
        }
        return #"{"tags":[],"subscriptions":[],"itemRefs":[],"items":[],"unreadcounts":[]}"#
    }

    /// Installing also zeroes the recorder — see `BackgroundPushTests`.
    private nonisolated static func installServer() {
        StubURLProtocol.install { request in
            if request.path.contains("ClientLogin") { return .ok("Auth=stub-token") }
            if request.path.hasSuffix("/token") { return .ok("stub-edit-token") }
            if request.path.contains("edit-tag") { return .ok("OK") }
            return .ok(payload(forPath: request.path))
        }
    }

    private static func pulled() -> Bool {
        StubURLProtocol.requests.map(\.path).contains { $0.hasSuffix("stream/items/ids") }
    }

    @MainActor
    private func makeEnvironment() -> AppEnvironment {
        let suite = "ca.pickysysadmin.Pondscroll.reducedResourceUsageTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AppEnvironment(
            credentialStore: InMemoryCredentialStore(Self.account),
            defaults: defaults,
            inMemory: true,
            session: StubURLProtocol.makeSession(),
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )
    }

    // MARK: - What is held

    @Test("The launch sync is held back and makes no request")
    @MainActor
    func automaticRefreshIsHeld() async {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        environment.prefersReducedResourceUsage = true
        await environment.refresh(userInitiated: false)

        #expect(StubURLProtocol.requests.isEmpty)
        #expect(environment.isRefreshDeferred)
        #expect(environment.lastSyncedAt == nil)
    }

    /// Apple's guidance: don't start expensive work in response to the
    /// preference changing. A preference that flips back and forth would
    /// otherwise sync on every flip.
    @Test("Clearing the preference runs nothing by itself")
    @MainActor
    func clearingAloneRunsNothing() async {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        environment.prefersReducedResourceUsage = true
        await environment.refresh(userInitiated: false)
        environment.prefersReducedResourceUsage = false

        #expect(StubURLProtocol.requests.isEmpty)
        #expect(environment.isRefreshDeferred)
    }

    @Test("Returning to the foreground runs the held sync")
    @MainActor
    func catchUpRunsTheHeldRefresh() async {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        environment.prefersReducedResourceUsage = true
        await environment.refresh(userInitiated: false)
        environment.prefersReducedResourceUsage = false
        await environment.catchUpOnDeferredWork()

        #expect(Self.pulled())
        #expect(!environment.isRefreshDeferred)
        #expect(environment.lastSyncedAt != nil)
    }

    @Test("Returning while still reduced keeps holding")
    @MainActor
    func catchUpWhileReducedHolds() async {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        environment.prefersReducedResourceUsage = true
        await environment.refresh(userInitiated: false)
        await environment.catchUpOnDeferredWork()

        #expect(StubURLProtocol.requests.isEmpty)
        #expect(environment.isRefreshDeferred)
    }

    /// Every return to the foreground calls the catch-up, so with nothing held
    /// it has to cost nothing.
    @Test("Returning with nothing held makes no request")
    @MainActor
    func catchUpWithNothingHeldIsFree() async {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        await environment.catchUpOnDeferredWork()

        #expect(StubURLProtocol.requests.isEmpty)
    }

    @Test("The launch favicon backfill is held, and released on returning")
    @MainActor
    func iconBackfillIsHeld() async {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        environment.prefersReducedResourceUsage = true
        await environment.loadFromCache()
        #expect(environment.isIconBackfillDeferred)

        environment.prefersReducedResourceUsage = false
        await environment.catchUpOnDeferredWork()
        #expect(!environment.isIconBackfillDeferred)
    }

    // MARK: - What is not

    @Test("A user-initiated refresh goes ahead, and satisfies the held one")
    @MainActor
    func userRefreshIsNotHeld() async {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        environment.prefersReducedResourceUsage = true
        await environment.loadFromCache()
        await environment.refresh(userInitiated: false)
        await environment.refresh(userInitiated: true)

        #expect(Self.pulled())
        #expect(!environment.isRefreshDeferred)
        #expect(!environment.isIconBackfillDeferred)

        // Already caught up, so returning has nothing left to send.
        Self.installServer()
        environment.prefersReducedResourceUsage = false
        await environment.catchUpOnDeferredWork()
        #expect(StubURLProtocol.requests.isEmpty)
    }

    /// Issue #69's push protects read state, so it is never optional work.
    @Test("Pushing unsent read state is not held")
    @MainActor
    func pushIsNotHeld() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        await environment.refresh(userInitiated: true)
        try await environment.queue.setRead(Sample.itemID(Self.firstItem), true)

        environment.prefersReducedResourceUsage = true
        Self.installServer()
        await environment.pushPendingChanges()

        #expect(try await environment.store.pendingOperations().isEmpty)
        #expect(StubURLProtocol.requests.map(\.path).contains { $0.contains("edit-tag") })
    }
}
