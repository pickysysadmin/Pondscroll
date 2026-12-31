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
        larger.tapOrClick()
        larger.tapOrClick()

        XCTAssertTrue(
            reset.isEnabled,
            "Two taps on larger text left the settings reading as default"
        )
        app.terminate()

        // Second launch keeps the suite. Without this argument every launch
        // starts clean and this test could never fail.
        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])

        // The first launch left the reader open, so this one restores it. Waiting
        // for it rather than going through `openArticleList`: Pane 2 is on screen
        // briefly before the restore pushes the reader, and a helper that looks in
        // that moment returns early and waits on rows the reader then covers (#96).
        XCTAssertTrue(
            UITest.element("reader.body", in: relaunched).waitForExistence(timeout: 30),
            "The reader did not come back on relaunch"
        )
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

        resetAgain.tapOrClick()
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
        larger.tapOrClick()
        larger.tapOrClick()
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
    /// A UI-test launch is denied the ubiquitous store outright, so a test can
    /// never write the developer's real iCloud account. That leaves the toggle
    /// disabled here, on any build. The cross-device checks are manual:
    /// `docs/notes/03-iCloudImplementation.md` §6.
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

    /// The app-icon picker writes a choice that survives a relaunch.
    ///
    /// iOS only, and absent by construction on the Mac: `setAlternateIconName`
    /// is UIKit's, and `AppIconChanger.isSupported` is what keeps Settings from
    /// drawing a control AppKit could not honour. The macOS half of this is the
    /// assertion below that the row *isn't* there.
    ///
    /// **This tap changes no icon.** `AppEnvironment.applyAppIcon()` returns
    /// early under UI test, precisely so the system's "You have changed the icon"
    /// alert doesn't land on top of the runner. What is under test is the
    /// setting's round trip, which is the half that can regress silently.
    @MainActor
    func testAppIconChoiceSurvivesRelaunch() throws {
        #if os(macOS)
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openSettings(in: app), "Settings did not open")
        // Scrolled to a neighbour first: a row that is merely off-screen would
        // otherwise read the same as a row that isn't drawn at all.
        XCTAssertTrue(
            UITest.scrollTo("settings.appearance.theme", in: app),
            "The Appearance section never appeared"
        )
        XCTAssertFalse(
            UITest.element("settings.appearance.appIcon", in: app).exists,
            "macOS offers an app-icon picker it has no API to apply"
        )
        #else
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openSettings(in: app), "Settings did not open")
        XCTAssertTrue(
            UITest.scrollTo("settings.appearance.appIcon", in: app),
            "The app-icon picker never appeared"
        )

        let picker = UITest.element("settings.appearance.appIcon", in: app)
        let light = picker.descendants(matching: .any)["Light"].firstMatch
        XCTAssertTrue(light.waitForExistence(timeout: 5), "No Light segment in the icon picker")
        XCTAssertFalse(light.isSelected, "A wiped scratch suite should start on the dark icon")
        light.tapOrClick()
        app.terminate()

        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        XCTAssertTrue(UITest.openArticleList(in: relaunched), "Pane 2 did not appear on relaunch")
        XCTAssertTrue(UITest.openSettings(in: relaunched), "Settings did not open on relaunch")
        XCTAssertTrue(
            UITest.scrollTo("settings.appearance.appIcon", in: relaunched),
            "The app-icon picker never appeared on relaunch"
        )
        let lightAgain = UITest.element("settings.appearance.appIcon", in: relaunched)
            .descendants(matching: .any)["Light"].firstMatch
        XCTAssertTrue(lightAgain.waitForExistence(timeout: 5), "No Light segment after relaunch")
        XCTAssertTrue(lightAgain.isSelected, "The icon choice came back at its default")
        #endif
    }

    /// Summaries stay on the device until the reader says otherwise, and the
    /// choice is remembered (#76).
    ///
    /// Only the setting is under test. No article is summarized, so nothing is
    /// sent to Private Cloud Compute.
    @MainActor
    func testSummaryPreferenceStartsOnDeviceAndSurvivesRelaunch() throws {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openSettings(in: app), "Settings did not open")
        // The row under the picker, so a missing picker isn't just off-screen.
        XCTAssertTrue(UITest.scrollTo("settings.ai.prompt", in: app), "No Summaries section")
        let picker = UITest.element("settings.ai.preference", in: app)
        try XCTSkipUnless(
            picker.exists,
            "This machine or build has no Private Cloud Compute to offer"
        )
        XCTAssertTrue(shows("This Device Only", picker), "Something is sent to Apple by default")

        picker.tapOrClick()
        let choice = app.descendants(matching: .any)["Private Cloud for Long Articles"]
            .firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "The picker's menu did not open")
        choice.tapOrClick()
        app.terminate()

        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        XCTAssertTrue(UITest.openArticleList(in: relaunched), "Pane 2 did not appear on relaunch")
        XCTAssertTrue(UITest.openSettings(in: relaunched), "Settings did not open on relaunch")
        XCTAssertTrue(
            UITest.scrollTo("settings.ai.preference", in: relaunched),
            "The picker never appeared on relaunch"
        )
        XCTAssertTrue(
            shows(
                "Private Cloud for Long Articles",
                UITest.element("settings.ai.preference", in: relaunched)
            ),
            "The choice came back at its default"
        )
    }

    /// A menu picker reports its choice in its value on one platform and its
    /// label on another.
    @MainActor
    private func shows(_ choice: String, _ picker: XCUIElement) -> Bool {
        picker.label.contains(choice) || (picker.value as? String)?.contains(choice) == true
    }
}
