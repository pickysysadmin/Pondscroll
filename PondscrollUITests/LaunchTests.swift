//
//  LaunchTests.swift
//  PondscrollUITests
//

import XCTest
#if canImport(UIKit)
import UIKit
#endif

/// Launch coverage for the Chunk 4 shell.
///
/// Chunk 0's `root.placeholder` assertion is gone with the placeholder itself.
/// The app now launches into a `NavigationSplitView` with Pane 1 in the sidebar;
/// full three-pane navigation coverage is Chunk 10's.
///
/// Every test launches with `-PondscrollUITesting`, which swaps in an in-memory
/// container and suppresses the automatic launch sync. Without it a UI test run
/// would sync the shared dev account and mutate read state — the same hazard
/// that made `PondscrollTests` non-parallelizable.
///
/// `nonisolated` because the project sets `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`,
/// which would otherwise clash with `XCTestCase`'s nonisolated overrides. Individual
/// tests opt back into the main actor where they drive the UI.
///
/// **This file launches with an empty cache and nothing else does** — `#30`
/// read `testAppLaunchesIntoPane1` as a duplicate of `NavigationTests`'s first
/// block, and it isn't. Every test there launches `UITest.seeded`, so the shell
/// they prove is one with rows in it. A split view that only resolves its
/// columns once the fixture has landed would pass all of them and fail here.
nonisolated final class LaunchTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-PondscrollUITesting"]
        app.launch()
        return app
    }

    /// iPhone collapses the split into a stack, so only one column is on
    /// screen at a time. iPad and Mac show both.
    @MainActor
    private var isCompact: Bool {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    @MainActor
    func testAppLaunchesIntoPane1() {
        let app = launchApp()

        // Pane 1 on every platform. A collapsed split view shows whichever
        // column the selection points at, and Pondscroll selects `.all` at
        // launch — without `preferredCompactColumn` the iPhone would open
        // straight into Pane 2.
        let sidebar = app.descendants(matching: .any)["sidebar.root"]
        XCTAssertTrue(
            sidebar.waitForExistence(timeout: 10),
            "Pane 1 did not appear within 10 seconds of launch"
        )

        if !isCompact {
            XCTAssertTrue(
                app.descendants(matching: .any)["articles.root"].waitForExistence(timeout: 5),
                "The detail column did not appear alongside the sidebar"
            )
        }
    }

    @MainActor
    func testSidebarShowsItsChrome() {
        let app = launchApp()

        let sidebar = app.descendants(matching: .any)["sidebar.root"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10), "Pane 1 did not appear")

        // The header block and the Unread row exist with no account and an empty
        // cache — the sidebar has to render before anything has synced.
        XCTAssertTrue(
            app.descendants(matching: .any)["sidebar.host"].exists,
            "Pane 1's header has no host row"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["sidebar.syncStatus"].exists,
            "Pane 1's header has no sync status"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["sidebar.row.all"].exists,
            "Pane 1 has no Unread row"
        )
    }

    /// Pane 2's bottom bar, on an empty in-memory cache and with no account —
    /// so this touches neither the network nor the dev account, and is safe in
    /// a parallelized target.
    @MainActor
    func testArticleListShowsItsBottomBar() {
        let app = launchApp()

        let sidebar = app.descendants(matching: .any)["sidebar.root"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10), "Pane 1 did not appear")

        // A collapsed split view shows one column at a time, so the phone has to
        // be pushed into Pane 2 first.
        if isCompact {
            let unread = app.descendants(matching: .any)["sidebar.row.all"]
            XCTAssertTrue(unread.waitForExistence(timeout: 5), "The Unread row did not appear")
            unread.tapOrClick()
        }

        let list = app.descendants(matching: .any)["articles.root"]
        XCTAssertTrue(list.waitForExistence(timeout: 5), "Pane 2 did not appear")

        // Mark-all-as-read is present but disabled: an empty cache has nothing
        // unread, which is the case where `markAllRead(in:)` returns nil.
        let markAll = app.descendants(matching: .any)["articles.bar.markAllRead"]
        XCTAssertTrue(markAll.waitForExistence(timeout: 5), "Mark all as read is missing")
        XCTAssertFalse(markAll.isEnabled, "Mark all as read should be disabled with nothing unread")

        XCTAssertTrue(
            app.descendants(matching: .any)["articles.bar.unread"].exists,
            "The unread filter is missing from Pane 2's bar"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["articles.bar.all"].exists,
            "The show-all filter is missing from Pane 2's bar"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["articles.bar.search"].exists,
            "Search is missing from Pane 2's bar"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["articles.bar.typography"].exists,
            "Text options are missing from Pane 2's bar"
        )
    }

    /// The search field is a control inside a list row, and Chunk 4 learned that
    /// a selectable row otherwise swallows one whole.
    @MainActor
    func testSearchButtonRevealsAReachableField() {
        let app = launchApp()

        let sidebar = app.descendants(matching: .any)["sidebar.root"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10), "Pane 1 did not appear")

        if isCompact {
            let unread = app.descendants(matching: .any)["sidebar.row.all"]
            XCTAssertTrue(unread.waitForExistence(timeout: 5), "The Unread row did not appear")
            unread.tapOrClick()
        }

        let search = app.descendants(matching: .any)["articles.bar.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "Search button did not appear")
        search.tapOrClick()

        let field = app.descendants(matching: .any)["articles.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Search field is unreachable")
    }

    /// The gear opens Settings, and Settings is where the account now lives.
    ///
    /// iOS only: macOS draws no gear at all, because
    /// `ToolbarItem(placement: .navigation)` puts it in the unified window
    /// toolbar beside Pane 2's title. That platform gets a `Settings` scene on
    /// ⌘, instead, which is covered by the Chunk 7 walkthrough rather than here
    /// — driving a separate settings window is Chunk 10's job.
    #if os(macOS)
    /// Issue #110. With no account the sign-in sheet can't be dismissed and the
    /// window can't be closed, so this button is the only way out short of
    /// Force Quit.
    ///
    /// Clicks it and waits for the app to exit, rather than only looking for
    /// it: a version that drew the button in a row of its own over the form
    /// showed it but never received the click.
    @MainActor
    func testQuitButtonLeavesTheSignInSheet() {
        let app = UITest.launch(extra: [UITest.needsAccount])

        let quit = UITest.element("account.quit", in: app)
        XCTAssertTrue(quit.waitForExistence(timeout: 10), "The sign-in sheet offered no Quit button")
        quit.tapOrClick()

        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "Quit Pondscroll did not quit the app")
    }
    #endif

    #if !os(macOS)
    @MainActor
    func testSettingsButtonOpensSettings() {
        let app = launchApp()

        // `.firstMatch`: a toolbar button's identifier matches both the button
        // and its image, and the plain subscript throws on two matches.
        let settings = app.buttons["sidebar.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings button did not appear")
        settings.tapOrClick()

        let root = app.descendants(matching: .any)["settings.root"]
        XCTAssertTrue(root.waitForExistence(timeout: 5), "Settings did not appear")

        // One control from each end of the screen, on an empty cache with no
        // account. Everything below the fold has to be scrolled to first — see
        // `scrollTo`.
        // Named, because this one is load-bearing: the row is drawn only when
        // `environment.needsAccount`, so its absence used to mean the launch had
        // adopted a real account out of the device Keychain. That is fixed, but
        // an empty `XCTAssertTrue failed` here cost a diagnostic run to identify
        // by elimination.
        XCTAssertTrue(
            app.descendants(matching: .any)["settings.account.signIn"].exists,
            "Settings offers no sign-in row on a launch with no account"
        )
        XCTAssertTrue(scrollTo("settings.cache.retention", in: app), "The retention picker never appeared")
        // Issue #56's control, in the same section. Present on a launch with no
        // account because it is what the cache — which outlives the account —
        // is cleared with; `clearCache` refuses without one rather than the row
        // disappearing.
        XCTAssertTrue(scrollTo("settings.cache.clear", in: app), "The Clear Cache button never appeared")
        XCTAssertTrue(scrollTo("settings.icloud.toggle", in: app), "The iCloud toggle never appeared")
    }

    /// Scrolls until an identifier resolves, or gives up.
    ///
    /// A `Form` is lazy: a row below the fold doesn't exist in the accessibility
    /// tree at all, so `exists` is false rather than the row being merely
    /// offscreen. How far down the fold sits differs per device — the iPad
    /// presents Settings as a form sheet, the phone full screen — so the number
    /// of rows visible at launch isn't something a test can assume.
    @MainActor
    private func scrollTo(_ identifier: String, in app: XCUIApplication) -> Bool {
        let element = app.descendants(matching: .any)[identifier]
        for _ in 0..<8 {
            if element.exists { return true }
            app.swipeUp()
        }
        return element.exists
    }
    #endif
}
