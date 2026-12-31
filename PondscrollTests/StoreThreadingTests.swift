//
//  StoreThreadingTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import SwiftData
@testable import Pondscroll

/// Pins #94: the store's work runs off the main thread.
///
/// It didn't while `SwiftDataStore` was a `@ModelActor`. That macro's executor
/// ran every call on the main thread, so a 110 ms search fetch was a 110 ms
/// stall of the UI. Nothing else would catch a regression: every store test
/// still passes when the store runs on main, just slower.
@Suite("Store threading")
struct StoreThreadingTests {

    @Test("A store built on the main actor runs off the main thread")
    func builtOnMain() async throws {
        let store = try makeTestStore()

        #expect(await store.runsOnMainThread() == false)
    }

    @Test("A store built off the main actor runs off the main thread")
    func builtDetached() async throws {
        let store = try await Task.detached { try makeTestStore() }.value

        #expect(await store.runsOnMainThread() == false)
    }

    /// #122: a context made in `init` was made on main, because a synchronous
    /// actor init runs on its caller's thread. SwiftData then logged
    /// "Unbinding from the main queue" on its first use off main.
    @Test("A store built on the main actor creates its context off the main thread")
    @MainActor
    func contextCreatedOffMain() async throws {
        let store = try makeTestStore()

        #expect(await store.contextWasCreatedOnMainThread == nil)
        _ = try await store.unreadCounts()
        #expect(await store.contextWasCreatedOnMainThread == false)
    }

    @Test("A long store call doesn't stall the main actor")
    func mainActorKeepsRunning() async throws {
        let store = try makeTestStore()

        // The store blocks its own thread for 200 ms, standing in for a large
        // fetch. On main, the heartbeat would see a ~200 ms gap.
        let gap = await longestMainActorGap {
            await store.block(for: 0.2)
        }

        #expect(gap < .milliseconds(100), "main actor stalled for \(gap)")
    }
}

private extension SwiftDataStore {
    func runsOnMainThread() -> Bool {
        // Touch the context so the check runs where real store work runs.
        _ = try? modelContext.fetchCount(FetchDescriptor<Article>())
        return Thread.isMainThread
    }

    func block(for seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}

/// The longest stretch the main actor went without running while `work` ran.
///
/// The heartbeat has to be running before the work starts. If the work blocks
/// main and the heartbeat starts with it, its first tick lands after the work
/// and reports ~2 ms, hiding the stall entirely.
@MainActor
private func longestMainActorGap(_ work: () async -> Void) async -> Duration {
    let clock = ContinuousClock()
    var longest = Duration.zero
    let state = Beat()
    var started = false
    let beat = Task { @MainActor in
        started = true
        var last = clock.now
        while state.running {
            try? await Task.sleep(for: .milliseconds(1))
            let now = clock.now
            longest = max(longest, now - last)
            last = now
        }
    }
    while !started { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(5))
    await work()
    state.running = false
    await beat.value
    return longest
}

/// Whether the loop above should go on. A class, so the loop's task reads the
/// caller's change instead of a copy.
@MainActor
private final class Beat {
    var running = true
}
