//
//  SettingsRoundTripTests.swift
//  PondscrollUITests
//

import XCTest

/// A setting changed in a typography popover reaches storage and comes back
/// after a relaunch.
///
/// Driven from the reader's popover and Pane 2's, because Chunk 11 took the
/// duplicate text controls off the Settings screen — the panes own their own
/// type now, and this is where the writes come from.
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
    func testReaderFontSizeChangeSurvivesRelaunchAndResets() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not open")
        XCTAssertTrue(
            UITest.openTypography("reader.typography", in: app, expecting: "reader.type.reset"),
            "The reader's typography popover did not open"
        )

        let reset = UITest.element("reader.type.reset", in: app)
        XCTAssertFalse(
            reset.isEnabled,
            "A wiped scratch suite should start at the defaults, with nothing to reset"
        )

        let larger = UITest.element("reader.type.larger", in: app)
        XCTAssertTrue(larger.waitForExistence(timeout: 5), "The larger-text button is missing")
        larger.tap()
        larger.tap()

        XCTAssertTrue(
            reset.isEnabled,
            "Two taps on larger text left the settings reading as default"
        )
        app.terminate()

        // Second launch keeps the suite. Without this argument every launch
        // starts clean and this test could never fail.
        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        XCTAssertTrue(UITest.openArticleList(in: relaunched), "Pane 2 did not appear on relaunch")
        XCTAssertTrue(UITest.openFirstArticle(in: relaunched), "The reader did not open on relaunch")
        XCTAssertTrue(
            UITest.openTypography(
                "reader.typography",
                in: relaunched,
                expecting: "reader.type.reset"
            ),
            "The reader's typography popover did not open on relaunch"
        )

        let resetAgain = UITest.element("reader.type.reset", in: relaunched)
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

    /// Pane 2's own size is stored apart from Pane 3's: changing the list's
    /// leaves the reader's alone.
    @MainActor
    func testArticleListFontSizeIsIndependentOfTheReader() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(
            UITest.openTypography(
                "articles.bar.typography",
                in: app,
                expecting: "articles.type.reset"
            ),
            "Pane 2's typography popover did not open"
        )

        let listReset = UITest.element("articles.type.reset", in: app)
        XCTAssertFalse(listReset.isEnabled, "Pane 2 did not start at its defaults")

        let larger = UITest.element("articles.type.larger", in: app)
        XCTAssertTrue(larger.waitForExistence(timeout: 5), "The larger-text button is missing")
        larger.tap()
        larger.tap()
        XCTAssertTrue(listReset.isEnabled, "Two taps on larger text wrote nothing")

        // Relaunching rather than dismissing the popover and carrying on: a tap
        // outside it in Pane 2 lands on a row, which navigates. The second
        // launch checks persistence at the same time.
        app.terminate()

        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        XCTAssertTrue(UITest.openArticleList(in: relaunched), "Pane 2 did not appear on relaunch")
        XCTAssertTrue(
            UITest.openTypography(
                "articles.bar.typography",
                in: relaunched,
                expecting: "articles.type.reset"
            ),
            "Pane 2's typography popover did not open on relaunch"
        )
        XCTAssertTrue(
            UITest.element("articles.type.reset", in: relaunched).isEnabled,
            "Pane 2's text size came back at its default — the change didn't persist"
        )
        XCTAssertTrue(
            UITest.dismissPopover("articles.type.reset", in: relaunched),
            "Pane 2's typography popover would not close"
        )

        XCTAssertTrue(UITest.openFirstArticle(in: relaunched), "The reader did not open")
        XCTAssertTrue(
            UITest.openTypography(
                "reader.typography",
                in: relaunched,
                expecting: "reader.type.reset"
            ),
            "The reader's typography popover did not open"
        )
        XCTAssertFalse(
            UITest.element("reader.type.reset", in: relaunched).isEnabled,
            "Pane 2's text size changed the reader's too"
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
