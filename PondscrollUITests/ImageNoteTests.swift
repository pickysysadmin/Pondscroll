//
//  ImageNoteTests.swift
//  PondscrollUITests
//

import XCTest

/// An image's hover text, folded under it in the reader (#119).
///
/// Where the note lands and what's left out are pinned in `ImageNotesTests`;
/// what only a running web view can show is that the fold starts shut and a
/// tap opens it — a `<details>` with content JavaScript off.
nonisolated final class ImageNoteTests: XCTestCase {

    /// `UITestFixture.imageNoteText`, which this target can't import.
    private let noteText = "A heron, reading over your shoulder."

    override func setUp() {
        continueAfterFailure = false
    }

    /// Duplicated by: `ImageNotesTests.bareImage` (placement) and
    /// `ArticleReaderModelTests.bodyCarriesHoverText` (the reader's body).
    @MainActor
    func testHoverTextIsFoldedUntilTapped() throws {
        // XCUITest can't see into a rendered web document on macOS.
        #if os(macOS)
        throw XCTSkip("The reader's web content isn't visible to XCUITest on macOS")
        #else
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        // The second row is `UITestFixture.imageNoteArticleIndex`.
        UITest.articleRows(in: app).element(boundBy: 1).tapOrClick()
        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 10),
            "The reader did not open"
        )

        let label = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Hover text'")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 10), "No hover-text fold under the image")

        let text = app.webViews.staticTexts[noteText]
        XCTAssertFalse(text.exists, "The hover text is showing before it was asked for")

        label.tapOrClick()
        XCTAssertTrue(text.waitForExistence(timeout: 5), "Tapping the fold did not show the hover text")
        #endif
    }
}
