//
//  TipJarTests.swift
//  PondscrollUITests
//

import XCTest

/// The support screen, always against `FakeTipStore`. UI tests never
/// reach StoreKit, so the purchase sheet itself isn't covered here.
nonisolated final class TipJarTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testButtonIsAbsentWithNoOffers() throws {
        let app = UITest.launch()
        XCTAssertTrue(UITest.openSettings(in: app))

        // A row in the same section, further down than the button would be.
        XCTAssertTrue(UITest.scrollTo("settings.about.acknowledgements", in: app))
        XCTAssertTrue(UITest.element("settings.about.feedback", in: app).exists)
        XCTAssertFalse(UITest.element("settings.about.support", in: app).exists)
    }

    @MainActor
    func testButtonOpensTheScreenAndARowReachesTheThankYou() throws {
        let app = UITest.launch(extra: [UITest.tipOffers])
        XCTAssertTrue(UITest.openSettings(in: app))

        XCTAssertTrue(UITest.scrollTo("settings.about.support", in: app))
        UITest.element("settings.about.support", in: app).tapOrClick()

        let row = UITest.element("support.tip.small", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The support screen did not open")
        XCTAssertFalse(UITest.element("support.status", in: app).exists)

        row.tapOrClick()
        XCTAssertTrue(UITest.element("support.status", in: app).waitForExistence(timeout: 10))

        UITest.element("support.done", in: app).tapOrClick()
        XCTAssertTrue(
            UITest.element("settings.about.support", in: app).waitForExistence(timeout: 10),
            "Done did not return to Settings"
        )
    }
}
