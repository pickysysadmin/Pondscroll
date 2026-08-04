//
//  LaunchTests.swift
//  PondscrollUITests
//

import XCTest

/// Chunk 0 smoke test. Proves the UI test target launches the app and can find
/// elements by identifier. Chunk 4 replaces the placeholder assertion with real
/// three-pane navigation coverage.
/// `nonisolated` because the project sets `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`,
/// which would otherwise clash with `XCTestCase`'s nonisolated overrides. Individual
/// tests opt back into the main actor where they drive the UI.
nonisolated final class LaunchTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAppLaunchesAndShowsRoot() {
        let app = XCUIApplication()
        app.launch()

        let root = app.descendants(matching: .any)["root.placeholder"]
        XCTAssertTrue(
            root.waitForExistence(timeout: 10),
            "Root view did not appear within 10 seconds of launch"
        )
    }
}
