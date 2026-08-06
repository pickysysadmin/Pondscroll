//
//  SettingsRoundTripTests.swift
//  PondscrollUITests
//

import XCTest

/// A setting changed on this screen reaches storage and comes back after a
/// relaunch.
///
/// Asserted through `isEnabled` rather than through displayed values. "Reset to
/// Defaults" is disabled exactly while the settings *are* the defaults, so it
/// is a one-bit report of whether anything was written — and every platform
/// reports `isEnabled`, whereas AppKit reports an empty label for the `Text`
/// showing the current size. Chunk 9 learned the same lesson waiting on a
/// status label that is always empty on the Mac.
///
/// Nothing here can touch the developer's own settings: a UI-test launch reads
/// and writes a scratch `UserDefaults` suite that is wiped at launch, unless
/// the run asks to keep it.
nonisolated final class SettingsRoundTripTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFontSizeChangeSurvivesRelaunchAndResets() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openSettings(in: app), "Settings did not open")

        // A `Form` is lazy in *both* directions, so the search goes down and
        // then back up past where it started.
        XCTAssertTrue(
            UITest.scrollTo("settings.appearance.reset", in: app),
            "The appearance section never appeared"
        )
        let reset = UITest.element("settings.appearance.reset", in: app)
        XCTAssertFalse(
            reset.isEnabled,
            "A wiped scratch suite should start at the defaults, with nothing to reset"
        )

        let larger = UITest.element("settings.appearance.larger", in: app)
        XCTAssertTrue(larger.waitForExistence(timeout: 5), "The larger-text button is missing")
        larger.tap()
        larger.tap()

        XCTAssertTrue(
            reset.isEnabled,
            "Two taps on larger text left the settings reading as default"
        )
        XCTAssertTrue(UITest.closeSettings(in: app), "Settings did not close")
        app.terminate()

        // Second launch keeps the suite. Without this argument every launch
        // starts clean and this test could never fail.
        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        XCTAssertTrue(UITest.openArticleList(in: relaunched), "Pane 2 did not appear on relaunch")
        XCTAssertTrue(UITest.openSettings(in: relaunched), "Settings did not open on relaunch")
        XCTAssertTrue(
            UITest.scrollTo("settings.appearance.reset", in: relaunched),
            "The appearance section never appeared on relaunch"
        )

        let resetAgain = UITest.element("settings.appearance.reset", in: relaunched)
        XCTAssertTrue(
            resetAgain.isEnabled,
            "The font size came back at its default — the change didn't persist"
        )

        resetAgain.tap()
        XCTAssertFalse(
            resetAgain.isEnabled,
            "Reset to Defaults left something non-default behind"
        )
    }

    /// The iCloud toggle reports itself unavailable, honestly.
    ///
    /// `CloudBackedSettingsStore` is written and unit-tested, but
    /// `com.apple.developer.ubiquity-kvstore-identifier` fails signing on a
    /// personal development team, so `Pondscroll.entitlements` sits in the repo
    /// unreferenced and there is no iCloud container to mirror to. The
    /// cross-device check the plan asks for stays owed; what *is* testable is
    /// that the toggle doesn't pretend. A UI-test launch is additionally denied
    /// the ubiquitous store outright, so this would be disabled here even on a
    /// paid team — which is why the assertion is on the disabled state alone
    /// and not on why.
    @MainActor
    func testCloudToggleIsDisabledAndOff() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openSettings(in: app), "Settings did not open")
        XCTAssertTrue(
            UITest.scrollTo("settings.icloud.toggle", in: app),
            "The iCloud toggle never appeared"
        )

        let toggle = UITest.element("settings.icloud.toggle", in: app)
        XCTAssertFalse(toggle.isEnabled, "The iCloud toggle offers a sync it cannot do")
    }
}
