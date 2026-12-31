//
//  AppShellTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("App shell — server address and sync chrome")
struct AppShellTests {

    // MARK: Server address

    @Test("A bare host gains https://")
    func bareHostGainsScheme() throws {
        // Typing `rss.example.com` means exactly one thing and refusing it is
        // pedantry.
        let url = try ServerAddress.parse("rss.example.com").get()
        #expect(url.absoluteString == "https://rss.example.com")
    }

    @Test("Surrounding whitespace is trimmed")
    func whitespaceIsTrimmed() throws {
        let url = try ServerAddress.parse("  https://rss.pickysysadmin.ca/  ").get()
        #expect(url.absoluteString == "https://rss.pickysysadmin.ca/")
    }

    // THREAT-MODEL I19
    @Test("http:// is rejected, not silently upgraded")
    func insecureSchemeIsRejected() {
        // Quietly changing what the user asked for is how a transport rule
        // becomes a surprise.
        guard case .failure(let error) = ServerAddress.parse("http://rss.pickysysadmin.ca") else {
            Issue.record("http:// should not be accepted")
            return
        }
        #expect(error == .insecureScheme("http"))
    }

    @Test("Some other scheme is rejected too")
    func otherSchemeIsRejected() {
        guard case .failure(let error) = ServerAddress.parse("ftp://rss.pickysysadmin.ca") else {
            Issue.record("ftp:// should not be accepted")
            return
        }
        #expect(error == .insecureScheme("ftp"))
    }

    @Test("An empty address is rejected")
    func emptyAddressIsRejected() {
        guard case .failure(let error) = ServerAddress.parse("   ") else {
            Issue.record("an empty address should not be accepted")
            return
        }
        #expect(error == .malformedServerURL(""))
    }

    @Test("An address with no host is rejected")
    func hostlessAddressIsRejected() {
        guard case .failure = ServerAddress.parse("https:///path") else {
            Issue.record("an address with no host should not be accepted")
            return
        }
    }

    // MARK: Sync state

    @Test("A clean report leaves the chrome quiet")
    func cleanReportIsIdle() {
        let report = SyncReport(serverUnreadCount: 45, fetchedArticles: 45)
        #expect(SyncState.afterSuccessfulPull(report) == .idle)
    }

    @Test("A refused push is a warning, not a failure")
    func pushFailureIsAWarning() {
        // Offline is the normal state for a reader. The pull still ran and the
        // change is still queued, so this reports rather than interrupts.
        var report = SyncReport()
        report.pushFailure = "The network connection was lost."
        report.pendingOperations = 2

        let state = SyncState.afterSuccessfulPull(report)
        let message = state.message ?? ""
        #expect(message.contains("2 changes"))
        #expect(message.contains("The network connection was lost."))
        if case .failed = state { Issue.record("a refused push must not read as a failed sync") }
    }

    @Test("One queued change reads in the singular")
    func singleQueuedChangeIsSingular() {
        var report = SyncReport()
        report.pushFailure = "nope"
        report.pendingOperations = 1
        #expect(SyncState.afterSuccessfulPull(report).message?.contains("1 change still") == true)
    }

    @Test("A truncated unread list is surfaced")
    func truncationIsSurfaced() {
        // The user is being told the app didn't see everything, which is also
        // why read-by-absence was skipped for that sync.
        var report = SyncReport()
        report.isTruncated = true
        let message = SyncState.afterSuccessfulPull(report).message ?? ""
        #expect(message.contains(String(GReaderClient.maxUnreadIDs)))
    }

    @Test("Ids the client couldn't read are surfaced")
    func discardedIDsAreSurfaced() {
        var report = SyncReport()
        report.discardedIDs = 4
        let message = SyncState.afterSuccessfulPull(report).message ?? ""
        #expect(message.contains("4 article ids"))
    }

    /// The ordering #44's warning got wrong.
    ///
    /// A discarded id is common — one unreadable id in a stream of 25,000 is an
    /// interop wrinkle, not an event — and testing it first meant its warning
    /// stood on every sync forever while the truncation notice never appeared,
    /// including where truncation was the actionable half. Both facts belong in
    /// the one sentence, and the incomplete list is what leads it.
    @Test("A discarded id does not hide a truncated pull")
    func truncationOutranksDiscardedIDs() {
        var report = SyncReport()
        report.isTruncated = true
        report.discardedIDs = 1
        let message = SyncState.afterSuccessfulPull(report).message ?? ""
        #expect(message.contains("1 article id"))
        #expect(message.contains("stopped checking early"))
    }

    /// And with nothing discarded, the ceiling still speaks for itself.
    @Test("A truncated pull with nothing discarded still names the ceiling")
    func truncationAloneNamesTheCeiling() {
        var report = SyncReport()
        report.isTruncated = true
        report.discardedIDs = 0
        let message = SyncState.afterSuccessfulPull(report).message ?? ""
        #expect(message.contains(String(GReaderClient.maxUnreadIDs)))
    }

    @Test("One unreadable id reads in the singular")
    func singleDiscardedIDIsSingular() {
        var report = SyncReport()
        report.discardedIDs = 1
        #expect(SyncState.afterSuccessfulPull(report).message?.contains("1 article id ") == true)
    }

    @Test("Unreadable ids outrank truncation")
    func discardedIDsOutrankTruncation() {
        // Discarded ids are usually *why* the pull stopped early, so the
        // ceiling message would send the user looking in the wrong place.
        var report = SyncReport()
        report.discardedIDs = 2
        report.isTruncated = true
        #expect(SyncState.afterSuccessfulPull(report).message?.contains("couldn't read") == true)
    }

    @Test("A refused push outranks unreadable ids")
    func pushFailureOutranksDiscardedIDs() {
        var report = SyncReport()
        report.pushFailure = "nope"
        report.discardedIDs = 2
        #expect(SyncState.afterSuccessfulPull(report).message?.contains("nope") == true)
    }

    @Test("A refused push outranks truncation")
    func pushFailureOutranksTruncation() {
        // Only one line fits, and a change the server refused is the one the
        // user can do something about.
        var report = SyncReport()
        report.pushFailure = "nope"
        report.isTruncated = true
        #expect(SyncState.afterSuccessfulPull(report).message?.contains("nope") == true)
    }

    // MARK: Read-by-absence (#54)

    @Test("A large read-by-absence sync says so")
    func largeMarkedReadIsSurfaced() {
        // The sync was correct to perform — the user read those elsewhere — so
        // this reports rather than asks. What it buys is the ability to tell a
        // big legitimate sync from a big wrong one.
        var report = SyncReport()
        report.markedRead = 400
        let state = SyncState.afterSuccessfulPull(report)
        #expect(state == .notice("400 articles were marked read on another device."))
    }

    @Test("The ordinary trickle of reading elsewhere is silent")
    func smallMarkedReadStaysIdle() {
        var report = SyncReport()
        report.markedRead = SyncState.markedReadNoticeThreshold - 1
        #expect(SyncState.afterSuccessfulPull(report) == .idle)
    }

    @Test("Every warning outranks the read-by-absence notice")
    func warningsOutrankTheNotice() {
        // Nothing in the notice is a problem, and one banner line has to carry
        // the ones that are.
        var truncated = SyncReport()
        truncated.markedRead = 400
        truncated.isTruncated = true
        #expect(
            SyncState.afterSuccessfulPull(truncated).message?
                .contains(String(GReaderClient.maxUnreadIDs)) == true
        )

        var discarded = SyncReport()
        discarded.markedRead = 400
        discarded.discardedIDs = 3
        #expect(SyncState.afterSuccessfulPull(discarded).message?.contains("couldn't read") == true)

        var refused = SyncReport()
        refused.markedRead = 400
        refused.pushFailure = "nope"
        #expect(SyncState.afterSuccessfulPull(refused).message?.contains("nope") == true)
    }

    @Test("The notice is not an error")
    func noticeIsNotAnError() {
        // The sidebar picks its icon by comparing against `.failed`, so a
        // notice that ever equalled one would draw the warning triangle.
        var report = SyncReport()
        report.markedRead = 400
        let state = SyncState.afterSuccessfulPull(report)
        let message = state.message ?? ""
        #expect(state != .failed(message))
        #expect(state != .warning(message))
    }

    // MARK: Status line

    @Test("Syncing beats everything else on the status line")
    func syncingWins() {
        #expect(SyncStatusText.describe(state: .syncing, lastSyncedAt: .now) == "Syncing…")
    }

    @Test("A never-synced install says so")
    func neverSynced() {
        #expect(SyncStatusText.describe(state: .idle, lastSyncedAt: nil) == "Never synced")
    }

    @Test("A completed sync shows when it happened")
    func completedSyncShowsTime() {
        // The formatted date is locale-dependent; only the branch is asserted.
        let text = SyncStatusText.describe(state: .idle, lastSyncedAt: .now)
        #expect(text.hasPrefix("Updated "))
    }

    @Test("A failed sync still shows the last successful time")
    func failureKeepsTheLastSyncTime() {
        // The failure itself goes in the banner. Blanking the timestamp would
        // lose the one thing that says how stale the cache is.
        let text = SyncStatusText.describe(state: .failed("boom"), lastSyncedAt: .now)
        #expect(text.hasPrefix("Updated "))
    }
}
