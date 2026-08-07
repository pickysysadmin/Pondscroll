//
//  NavigationTests.swift
//  PondscrollUITests
//

import XCTest

/// Three-pane navigation, scope selection and sticky read, against the seeded
/// fixture cache.
///
/// These are the tests Chunks 4–9 kept writing as temporary walkthroughs and
/// deleting, because an empty cache has nothing to open and a live account
/// can't be committed to. `-PondscrollUITestFixture` is what makes them
/// permanent: deterministic articles, no network, no shared account, and the
/// target stays parallelizable.
///
/// `nonisolated` for the reason `LaunchTests` documents — the project sets
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, which clashes with
/// `XCTestCase`'s nonisolated overrides.
nonisolated final class NavigationTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - The panes

    /// Pane 1 → Pane 2 → Pane 3 → back, on whichever shape this platform is.
    ///
    /// The iPhone collapses the split view into a stack, so the two shapes are
    /// asserted separately: on the phone Pane 1 goes away when Pane 2 arrives,
    /// and on the iPad and the Mac it stays.
    @MainActor
    func testNavigatesAllThreePanesAndBack() {
        let app = UITest.launch(UITest.seeded)

        let sidebar = UITest.element("sidebar.root", in: app)
        XCTAssertTrue(sidebar.waitForExistence(timeout: 20), "Pane 1 did not appear")

        if UITest.isCompact {
            XCTAssertFalse(
                UITest.element("articles.root", in: app).exists,
                "A collapsed split view should show Pane 1 alone at launch"
            )
        }

        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        if !UITest.isCompact {
            XCTAssertTrue(sidebar.exists, "Pane 1 should stay on screen beside Pane 2")
        }

        let firstRow = UITest.articleRows(in: app).element(boundBy: 0)
        firstRow.tap()

        let title = UITest.element("reader.title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Pane 3 did not appear")
        // The body is a `WKWebView`, so its *content* isn't assertable on macOS
        // — AppKit reports empty labels for a rendered web document. Its
        // presence and its frame are.
        let body = UITest.element("reader.body", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 10), "The reader has no body")
        XCTAssertGreaterThan(body.frame.height, 100, "The reader's body has no height")

        // `.firstMatch`: a toolbar button's identifier matches both the button
        // and its image, and the plain subscript throws on two matches.
        let close = app.buttons["reader.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "The reader has no close button")
        close.tap()

        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Closing the reader did not return to Pane 2"
        )
        XCTAssertFalse(title.exists, "The reader is still on screen after closing it")
    }

    /// Closing the reader and clicking the *same* row must open it again.
    ///
    /// This is the macOS defect Chunk 7 found and Chunk 10 owed: `List` kept the
    /// row selected after the reader popped, so re-clicking it was a no-op and a
    /// different row opened normally. It predates Chunk 7 — reproduced against
    /// Chunk 6's committed code — and the fix is `ArticleListView` clearing its
    /// selection when the stack empties. Asserted on every platform, because a
    /// regression here would be silent.
    @MainActor
    func testReopeningTheSameRowPushesTheReaderAgain() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let rowID = UITest.articleRows(in: app).element(boundBy: 0).identifier
        XCTAssertFalse(rowID.isEmpty, "The first row has no identifier")

        for attempt in 1...2 {
            let row = UITest.element(rowID, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Row missing on attempt \(attempt)")
            row.tap()

            let title = UITest.element("reader.title", in: app)
            XCTAssertTrue(
                title.waitForExistence(timeout: 10),
                "The reader did not open on attempt \(attempt) — the already-selected row is inert"
            )

            let close = app.buttons["reader.close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 5), "No close button on attempt \(attempt)")
            close.tap()
            XCTAssertTrue(
                UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
                "Did not return to Pane 2 on attempt \(attempt)"
            )
        }
    }

    /// Opening an article hides Pane 1; closing it brings Pane 1 back.
    ///
    /// iPad and Mac only. The phone's split view is collapsed, so Pane 1 is
    /// already off screen whenever Pane 2 or Pane 3 is on it and there is no
    /// hiding left to observe.
    @MainActor
    func testOpeningAnArticleHidesTheSidebar() throws {
        try XCTSkipIf(UITest.isCompact, "A collapsed split view shows one pane at a time anyway")

        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let sidebar = UITest.element("sidebar.root", in: app)
        XCTAssertTrue(sidebar.exists, "Pane 1 should be on screen before an article is opened")

        UITest.articleRows(in: app).element(boundBy: 0).tap()
        XCTAssertTrue(
            UITest.element("reader.title", in: app).waitForExistence(timeout: 10),
            "The reader did not open"
        )
        // The column animates out, so this is a wait rather than a bare read.
        XCTAssertTrue(
            waitForSidebar(sidebar, toExist: false),
            "Pane 1 is still on screen with an article open"
        )

        app.buttons["reader.close"].firstMatch.tap()
        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Closing the reader did not return to Pane 2"
        )
        XCTAssertTrue(
            waitForSidebar(sidebar, toExist: true),
            "Pane 1 did not come back after the reader closed"
        )
    }

    /// Polls the sidebar's existence, since `waitForExistence` only waits one
    /// way and this test needs both.
    @MainActor
    private func waitForSidebar(
        _ sidebar: XCUIElement,
        toExist expected: Bool,
        timeout: TimeInterval = 10
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if sidebar.exists == expected { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return sidebar.exists == expected
    }

    // MARK: - Sticky read

    /// An article opened under the Unread filter stays listed on return, and
    /// drops out only once a different one is opened.
    ///
    /// Asserted on identifiers alone. The row's read state is in its
    /// accessibility label, and AppKit's empty-label behaviour makes a label
    /// assertion a macOS-only failure waiting to happen — whereas "is this row
    /// still in the list" is the behaviour the plan actually specifies, and
    /// every platform reports it.
    @MainActor
    func testStickyReadKeepsTheOpenedRowUntilAnotherIsOpened() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        // The default filter is Unread, which is the only filter under which
        // sticky read is observable at all.
        let rows = UITest.articleRows(in: app)
        let firstID = rows.element(boundBy: 0).identifier
        let secondID = rows.element(boundBy: 1).identifier
        XCTAssertNotEqual(firstID, secondID, "The first two rows are the same element")

        openAndClose(firstID, in: app)
        XCTAssertTrue(
            UITest.element(firstID, in: app).waitForExistence(timeout: 10),
            "The article just read vanished from the Unread list — sticky read is not holding it"
        )

        openAndClose(secondID, in: app)
        XCTAssertTrue(
            UITest.element(secondID, in: app).waitForExistence(timeout: 10),
            "The second article should now be the sticky one"
        )
        // The sticky slot holds exactly one article, so the first has finally
        // left the Unread list.
        XCTAssertFalse(
            UITest.element(firstID, in: app).exists,
            "The previous sticky article is still listed after another was opened"
        )
    }

    /// Opening an article marks it read, so it survives a filter switch to All
    /// and is gone from Unread once it stops being sticky.
    @MainActor
    func testReadArticleRemainsUnderTheAllFilter() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let rows = UITest.articleRows(in: app)
        let firstID = rows.element(boundBy: 0).identifier
        let secondID = rows.element(boundBy: 1).identifier

        openAndClose(firstID, in: app)
        openAndClose(secondID, in: app)
        XCTAssertFalse(UITest.element(firstID, in: app).exists, "Sticky read did not release")

        UITest.element("articles.bar.all", in: app).tap()
        XCTAssertTrue(
            UITest.element(firstID, in: app).waitForExistence(timeout: 10),
            "The read article is missing from the All filter"
        )
    }

    // MARK: - Scope

    /// Selecting a different feed re-scopes Pane 2.
    ///
    /// The fixture assigns feeds round-robin, so the newest article overall
    /// belongs to `feed/1` and the newest in `feed/2` is a different one. That
    /// makes "the first row changed identity" a decisive check with no label
    /// reading anywhere in it.
    @MainActor
    func testSelectingAFeedRescopesTheList() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let allScopeFirstID = UITest.articleRows(in: app).element(boundBy: 0).identifier

        if UITest.isCompact {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(
                UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10),
                "Could not get back to Pane 1"
            )
        }

        let feedRow = UITest.element("sidebar.feed.feed/2", in: app)
        XCTAssertTrue(feedRow.waitForExistence(timeout: 10), "The fixture's second feed is missing")
        feedRow.tap()

        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Pane 2 did not appear for the selected feed"
        )
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The feed scope shows no rows")

        let feedScopeFirstID = UITest.articleRows(in: app).element(boundBy: 0).identifier
        XCTAssertNotEqual(
            feedScopeFirstID,
            allScopeFirstID,
            "Selecting a feed left the list showing the whole cache"
        )
    }

    /// Pane 1 shows only what it has something unread to show, and the Pane 2
    /// filter is what governs it. `Empty Shelf` is the row to watch: it has no
    /// feeds at all, so it is hidden under the unread filter on every run.
    @MainActor
    func testUnreadFilterHidesEmptyCategory() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let empty = UITest.element("sidebar.category.user/-/label/Empty Shelf", in: app)

        if UITest.isCompact { returnToSidebar(in: app) }
        // `exists`, not `waitForExistence`: the assertion is an absence, and the
        // sidebar has already been drawn by the time Pane 2 has rows.
        XCTAssertFalse(empty.exists, "A category with nothing unread is still in Pane 1")

        if UITest.isCompact {
            UITest.element("sidebar.row.all", in: app).tap()
            XCTAssertTrue(
                UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
                "Could not get back to Pane 2"
            )
        }
        let showAll = UITest.element("articles.bar.all", in: app)
        XCTAssertTrue(showAll.waitForExistence(timeout: 10), "Pane 2's filter is missing")
        showAll.tap()

        if UITest.isCompact { returnToSidebar(in: app) }
        XCTAssertTrue(
            empty.waitForExistence(timeout: 10),
            "Show all left the empty category hidden"
        )
    }

    /// A category with no feeds renders its empty state rather than the previous
    /// scope's rows. `Empty Shelf` exists in the fixture for the same reason the
    /// dev account has one.
    @MainActor
    func testEmptyCategoryShowsNoArticles() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        // Pane 1 hides what has nothing unread in it, and `Empty Shelf` has
        // nothing at all — the show-all filter is what puts it back on screen.
        let showAll = UITest.element("articles.bar.all", in: app)
        XCTAssertTrue(showAll.waitForExistence(timeout: 10), "Pane 2's filter is missing")
        showAll.tap()

        if UITest.isCompact { returnToSidebar(in: app) }

        let empty = UITest.element("sidebar.category.user/-/label/Empty Shelf", in: app)
        XCTAssertTrue(empty.waitForExistence(timeout: 10), "The empty category is missing from Pane 1")
        empty.tap()

        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Pane 2 did not appear for the empty category"
        )
        // Mark-all-as-read is disabled exactly when the scope has nothing
        // unread, which is a state every platform reports — unlike the empty
        // state's text.
        let markAll = UITest.element("articles.bar.markAllRead", in: app)
        XCTAssertTrue(markAll.waitForExistence(timeout: 10), "Pane 2's bar is missing")
        XCTAssertFalse(
            markAll.isEnabled,
            "An empty category should leave mark-all-as-read disabled"
        )
        XCTAssertEqual(UITest.articleRows(in: app).count, 0, "An empty category is showing rows")
    }

    /// The headline is the way out to the original article.
    ///
    /// **Not tapped.** Activating it hands the URL to the default browser, which
    /// takes the frontmost app away from the test and leaves the rest of the
    /// suite driving Safari. What's assertable without leaving is that the
    /// headline is a real control rather than a `Text` — a plain-styled `Button`
    /// looks identical to one, so nothing else on screen would say if the wiring
    /// were dropped — that it is hittable, and that what VoiceOver reads is the
    /// headline rather than the outbound glyph beside it.
    @MainActor
    func testReaderTitleIsAnActivatableWayOutToTheBrowser() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        UITest.articleRows(in: app).element(boundBy: 0).tap()

        let title = UITest.element("reader.title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Pane 3 did not appear")
        XCTAssertEqual(
            title.elementType,
            .button,
            "The headline is not a control — tapping it can't reach the original article"
        )
        XCTAssertTrue(title.isHittable, "The headline is a control nothing can tap")

        // The glyph lives inside the same `Text` as the words, and an `Image` in
        // a `Text` brings its own description with it. The explicit
        // `accessibilityLabel` is what keeps it out; this is what notices if it
        // is ever dropped.
        let label = title.label
        XCTAssertFalse(label.isEmpty, "The headline button has no VoiceOver label")
        XCTAssertFalse(
            label.lowercased().contains("arrow"),
            "The outbound glyph is being read as part of the headline: \(label)"
        )
    }

    // MARK: - Helpers

    /// Pops back to Pane 1 on the phone, where the split is a stack.
    @MainActor
    private func returnToSidebar(in app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(
            UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10),
            "Could not get back to Pane 1"
        )
    }

    @MainActor
    private func openAndClose(_ rowID: String, in app: XCUIApplication) {
        let row = UITest.element(rowID, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Row \(rowID) is missing")
        row.tap()

        XCTAssertTrue(
            UITest.element("reader.title", in: app).waitForExistence(timeout: 10),
            "The reader did not open on \(rowID)"
        )
        let close = app.buttons["reader.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "The reader has no close button")
        close.tap()
        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Closing the reader did not return to Pane 2"
        )
    }
}
