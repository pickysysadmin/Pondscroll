//
//  ReadingSessionRoundTripTests.swift
//  PondscrollUITests
//

import XCTest

/// Issue 32: switching to another app and back must not lose the article being
/// read.
///
/// **A relaunch is the right test for it, not a backgrounding.** What the user
/// hit was iOS killing the suspended app to reclaim its memory, and what came
/// back was a cold launch. `app.terminate()` followed by `launch()` is exactly
/// that sequence, and it is the only half of the problem a UI test can drive —
/// nothing in XCUITest asks the system to jetsam an app.
///
/// **The scroll offset is deliberately not asserted here.** A UI-test launch
/// runs on an in-memory container, so the cache the offset lives in goes with
/// the process; there is no way to write one in the first launch and read it in
/// the second. `ArticleStoreTests` and `ArticleReaderModelTests` cover the write
/// and the read, `ReaderDocumentTests` covers the script that applies it, and
/// what remains is an eyeball on a real device.
nonisolated final class ReadingSessionRoundTripTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAnOpenArticleComesBackAfterARelaunch() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not open")
        app.terminate()

        // Keeps what the first launch wrote. Without this argument the scratch
        // suite is wiped at launch and this test could never fail.
        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])

        // No tap of any kind between the launch and the assertion: the whole
        // complaint was having to find the article and open it again.
        XCTAssertTrue(
            UITest.element("reader.body", in: relaunched).waitForExistence(timeout: 30),
            "The relaunch landed on the launch screen rather than back in the article"
        )
        XCTAssertTrue(
            UITest.element("reader.close", in: relaunched).exists,
            "The reader is on screen without its toolbar, so the stack isn't really restored"
        )
    }

    /// Closing the article is a decision as much as opening one is. A relaunch
    /// that put the reader back after the user had shut it would be the same
    /// defect pointing the other way.
    @MainActor
    func testAClosedArticleStaysClosed() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not open")

        let close = app.buttons["reader.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10), "The reader's close button is missing")
        close.tapOrClick()
        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Closing the reader did not go back to Pane 2"
        )
        app.terminate()

        // Deliberately not `openArticleList`: that helper closes a restored
        // reader, which is exactly what this test is asserting never appears.
        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        let listOrSidebar = relaunched.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN {'articles.root', 'sidebar.root'}"))
        XCTAssertTrue(
            listOrSidebar.firstMatch.waitForExistence(timeout: 30),
            "The app didn't finish launching"
        )
        XCTAssertFalse(
            UITest.element("reader.body", in: relaunched).waitForExistence(timeout: 5),
            "The relaunch reopened an article the user had closed"
        )
    }

    /// The smaller half of the same loss: someone reading through everything
    /// rather than only the unread had to switch the filter back every launch.
    @MainActor
    func testTheArticleFilterSurvivesARelaunch() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")

        let all = app.buttons["articles.bar.all"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10), "The all-articles filter is missing")
        all.tapOrClick()
        XCTAssertTrue(all.isSelected, "Tapping the all-articles filter didn't select it")
        app.terminate()

        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        XCTAssertTrue(UITest.openArticleList(in: relaunched), "Pane 2 did not appear on relaunch")

        let allAgain = relaunched.buttons["articles.bar.all"].firstMatch
        XCTAssertTrue(
            allAgain.waitForExistence(timeout: 10),
            "The all-articles filter is missing on relaunch"
        )
        XCTAssertTrue(
            allAgain.isSelected,
            "The list came back on the unread filter — the choice didn't persist"
        )
    }
}
