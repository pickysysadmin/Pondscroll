//
//  BackgroundPushTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import SwiftUI
@testable import Pondscroll

/// Sync on the way out — issue #69.
///
/// Marking read writes the store and enqueues a row, and every drain there was
/// lived inside `SyncEngine.sync()`. So an iPad closed after a reading session
/// kept the read state to itself and the iPhone went on showing those articles
/// unread until something happened to sync. `AppEnvironment.pushPendingChanges()`
/// is the drain without the sync, and `BackgroundPush` is what calls it as the
/// app leaves the foreground.
///
/// Driven through the real `AppEnvironment`, `SwiftDataStore` and
/// `PendingOperationQueue` with only HTTP gated, for the reason `ClearCacheTests`
/// gives: the behaviour under test is the queue's and the environment's, so
/// mocking either would prove nothing.
@Suite("Pushing unsent changes on the way out", .serialized)
struct BackgroundPushTests {

    private static let account = GReaderCredentials(
        serverURL: URL(string: "https://rss.example.com")!,
        username: "eric",
        password: "api-password"
    )

    /// `nonisolated` for the reason the other suites give: the stub handler is
    /// `@Sendable` and runs on a `URLSession` loader thread, while the suite
    /// stays on the main actor where `AppEnvironment` lives.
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

    /// Installing also zeroes the recorder, which is how a test that has already
    /// synced asks "what did the *push* send?" — `reset()` would take the
    /// handler with it.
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
    private func makeEnvironment() -> AppEnvironment {
        let suite = "ca.pickysysadmin.Pondscroll.backgroundPushTests"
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

    // MARK: - When it fires

    /// The whole point of the phase policy, and the one part of this feature a
    /// test can pin without a device: iOS passes through `.inactive` for a
    /// notification banner or an app-switcher peek, and a push on each of those
    /// is a round trip for a session that has not ended.
    @Test("Only leaving the app counts as the end of a session")
    func onlyLeavingTheAppEndsTheSession() {
        #expect(BackgroundPush.endsTheSession(.background))
        #expect(!BackgroundPush.endsTheSession(.active))
        #if os(macOS)
        // Switching to another app is the whole signal there — a Mac window
        // that is open never reaches `.background` at all.
        #expect(BackgroundPush.endsTheSession(.inactive))
        #else
        #expect(!BackgroundPush.endsTheSession(.inactive))
        #endif
    }

    // MARK: - The push

    /// Issue #69 itself: read on one device, close the app, and the server is
    /// told without anyone having pulled to refresh.
    @Test("Queued read state reaches the server without a sync")
    @MainActor
    func pushSendsQueuedChanges() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        await environment.refresh(userInitiated: false)

        // Queued after the sync, so nothing else drains it — this is the change
        // that would have sat on the device until the next launch.
        try await environment.queue.setRead(Sample.itemID(Self.firstItem), true)
        #expect(try await environment.store.pendingOperations().count == 1)

        Self.installServer()
        await environment.pushPendingChanges()

        #expect(try await environment.store.pendingOperations().isEmpty)
        let paths = StubURLProtocol.requests.map(\.path)
        #expect(paths.contains { $0.contains("edit-tag") })
    }

    /// A push, not a sync. The pull is the expensive half and it rewrites the
    /// cache for a screen nobody is looking at; asserted on the wire because
    /// "it only pushes" is a claim about requests, not about intent.
    @Test("The push does not pull, and does not move the last-synced stamp")
    @MainActor
    func pushDoesNotPull() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        await environment.refresh(userInitiated: false)
        let stamp = environment.lastSyncedAt

        try await environment.queue.setRead(Sample.itemID(Self.firstItem), true)
        Self.installServer()
        await environment.pushPendingChanges()

        let paths = StubURLProtocol.requests.map(\.path)
        #expect(!paths.contains { $0.hasSuffix("stream/items/ids") })
        #expect(!paths.contains { $0.hasSuffix("stream/items/contents") })
        #expect(!paths.contains { $0.hasSuffix("subscription/list") })
        #expect(environment.lastSyncedAt == stamp)
    }

    /// The common case: an app closed having changed nothing. It has to cost
    /// nothing, or every switch away from Pondscroll is a wake-up and a round
    /// trip for a queue with nothing in it.
    @Test("An empty queue makes no request at all")
    @MainActor
    func pushWithNothingQueuedIsFree() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        await environment.refresh(userInitiated: false)

        Self.installServer()
        await environment.pushPendingChanges()

        #expect(StubURLProtocol.requests.isEmpty)
    }

    /// Offline is the normal state for a reader, so a push that fails is not an
    /// error — but it is the reason the other device is still out of date, and
    /// the user finds that out when they come back to the app.
    @Test("A push that fails keeps the changes and says so")
    @MainActor
    func pushReportsWhatItCouldNotSend() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        await environment.refresh(userInitiated: false)

        try await environment.queue.setRead(Sample.itemID(Self.firstItem), true)
        Self.installServer(editTagFails: true)
        await environment.pushPendingChanges()

        #expect(try await environment.store.pendingOperations().count == 1)
        let message = try #require(environment.syncState.message)
        #expect(message.contains("1 change still to send"))
    }

    /// The store must have one writer. A refresh arriving while the push is in
    /// flight — the shape of coming back to the app just as the background push
    /// gets going — joins it through the same slot rather than starting a second
    /// drain against the same rows.
    @Test("A refresh and a push at the same time drain the queue once")
    @MainActor
    func pushAndRefreshDoNotInterleave() async throws {
        Self.installServer()
        defer { StubURLProtocol.reset() }

        let environment = makeEnvironment()
        await environment.refresh(userInitiated: false)

        try await environment.queue.setRead(Sample.itemID(Self.firstItem), true)
        Self.installServer()

        async let refreshed: Void = environment.refresh(userInitiated: false)
        async let pushed: Void = environment.pushPendingChanges()
        _ = await (refreshed, pushed)

        #expect(try await environment.store.pendingOperations().isEmpty)
        let editTags = StubURLProtocol.requests.filter { $0.path.contains("edit-tag") }
        #expect(editTags.count == 1)
    }
}
