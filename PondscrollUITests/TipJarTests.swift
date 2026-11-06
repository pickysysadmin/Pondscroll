//
//  TipJarTests.swift
//  PondscrollUITests
//

import XCTest

/// The tip section in Settings, always against `FakeTipStore`. UI tests never
/// reach StoreKit, so the purchase sheet itself isn't covered here.
nonisolated final class TipJarTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSectionIsAbsentWithNoOffers() throws {
        let app = UITest.launch()
        XCTAssertTrue(UITest.openSettings(in: app))

        // About sits directly below the section, so getting there has scrolled
        // past wherever the section would be.
        XCTAssertTrue(UITest.scrollTo("settings.about.version", in: app))
        XCTAssertFalse(UITest.element("settings.tip.small", in: app).exists)
    }

    @MainActor
    func testRowTapsThroughToTheThankYou() throws {
        let app = UITest.launch(extra: [UITest.tipOffers])
        XCTAssertTrue(UITest.openSettings(in: app))

        XCTAssertTrue(UITest.scrollTo("settings.tip.yearly", in: app))
        XCTAssertFalse(UITest.element("settings.tip.status", in: app).exists)

        UITest.element("settings.tip.yearly", in: app).tapOrClick()

        XCTAssertTrue(UITest.scrollTo("settings.tip.status", in: app))
    }
}
