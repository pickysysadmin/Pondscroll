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
        XCTAssertTrue(app.descendants(matching: .any)["sidebar.host"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar.syncStatus"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["sidebar.row.all"].exists)
    }

    @MainActor
    func testSettingsButtonOpensTheAccountSheet() {
        let app = launchApp()

        let settings = app.descendants(matching: .any)["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings button did not appear")
        settings.tap()

        let account = app.descendants(matching: .any)["account.root"]
        XCTAssertTrue(account.waitForExistence(timeout: 5), "Account sheet did not appear")
    }
}
