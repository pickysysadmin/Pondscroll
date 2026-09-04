//
//  BackgroundPush.swift
//  Pondscroll
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Getting unsent read state off the device as a reading session ends.
///
/// Issue #69. Marking read is local-first — `PendingOperationQueue.setRead`
/// writes the store and enqueues a row — so a session that ends without a sync
/// leaves those rows on the device and the user's other device still shows the
/// articles unread. Nothing is lost; it pushes on the next launch. But "the next
/// launch" can be days, and in the meantime the phone contradicts the iPad.
///
/// **There is no reliable "on exit".** iOS does not deliver
/// `applicationWillTerminate` for a suspended app the user swipes out of the
/// switcher, so a push hung on termination would miss the exact case the issue
/// describes. Backgrounding is the signal that is actually delivered, and it
/// arrives while the process can still make a request — which is what this does
/// instead.
@MainActor
enum BackgroundPush {

    /// True for the phase change that means the reader has left the app.
    ///
    /// **iOS wants `.background`, not `.inactive`.** iOS passes through
    /// `.inactive` for a pulled-down notification banner, an app-switcher peek
    /// and Control Centre, none of which end a reading session; a network round
    /// trip on each of those is a battery cost for nothing.
    /// `ArticleReaderView` flushes scroll progress at `.inactive` because a
    /// local write is free, and this deliberately does not follow it.
    ///
    /// **macOS never reaches `.background` while a window is open**, so there
    /// `.inactive` — switching to another app — is the whole signal. Quitting
    /// is not used even though it sounds like the better moment: AppKit's
    /// termination callbacks are synchronous, and an async push started from one
    /// races the process exit it was meant to beat.
    nonisolated static func endsTheSession(_ phase: ScenePhase) -> Bool {
        #if os(macOS)
        phase != .active
        #else
        phase == .background
        #endif
    }

    /// Runs `work` with the process held awake for as long as the system allows.
    ///
    /// The assertion is what makes this worth doing at all: without one, iOS
    /// suspends the app on the way out of the foreground and the request is
    /// frozen mid-flight. With one, there are some tens of seconds — far more
    /// than one `edit-tag` needs.
    static func run(_ work: @escaping @MainActor @Sendable () async -> Void) {
        #if canImport(UIKit)
        let assertion = Assertion()
        // Begun before the work starts, not alongside it. An assertion asked for
        // after the system has already suspended the process is too late to
        // hold anything awake.
        assertion.begin()
        assertion.task = Task { @MainActor in
            await work()
            assertion.end()
        }
        #else
        Task { @MainActor in await work() }
        #endif
    }
}

#if canImport(UIKit)
/// One `beginBackgroundTask` assertion and the work it is holding awake.
///
/// A class rather than locals because the expiration handler and the task each
/// need to reach the other's state: the handler cancels the task, and whichever
/// of the two finishes first ends the assertion.
@MainActor
private final class Assertion {

    private var identifier = UIBackgroundTaskIdentifier.invalid
    var task: Task<Void, Never>?

    func begin() {
        identifier = UIApplication.shared.beginBackgroundTask(
            withName: "Pondscroll unsent read state"
        ) { [weak self] in
            // The system is done waiting. Cancelling first means the push stops
            // at its next checkpoint rather than being frozen mid-request, and
            // the assertion has to be ended here regardless — an expired
            // assertion left open is what gets an app killed.
            MainActor.assumeIsolated {
                self?.task?.cancel()
                self?.end()
            }
        }
    }

    /// Idempotent, and it has to be: the expiration handler and the completed
    /// task both call it, and ending an assertion twice — or ending `.invalid` —
    /// is a crash rather than a no-op.
    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
#endif
