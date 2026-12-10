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
///
/// **Four of these restate a rule that `ArticleListModelTests` and
/// `SidebarModelTests` already prove, and that is deliberate — see `#30`.** The
/// model tests prove the rule; these prove the view is wired to it. A filter
/// button bound to the wrong property, a row that keeps rendering after the
/// model dropped it, a category the sidebar never re-reads — every one of those
/// leaves the model tests green. The cost is one app launch each, and the
/// tests carry a `Duplicated by:` line naming the unit twin so the pairing
/// stays visible when either side changes.
nonisolated final class NavigationTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - Reading progress

    /// In the Bottom placement the meter is an overlay on the reader's bar, so
    /// the thing worth pinning is that it costs the bar nothing.
    ///
    /// **The placement is selected rather than assumed.** Issue 31 made Top the
    /// default, and this test is a claim about the bottom one — leaving it to a
    /// default would quietly turn it into a test of nothing the day the default
    /// moved again.
    ///
    /// **Presence is deliberately conditional.** The meter is drawn only when
    /// the document is taller than the viewport, and that is a property of the
    /// window rather than of the article: the fixture body scrolls on an iPhone
    /// and very often does not in a full-height Mac window. A test that
    /// required it would fail on the machine where the behaviour is correct.
    ///
    /// **Movement is not asserted either.** Driving a `WKWebView`'s scroll from
    /// XCUITest and reading a value back is the flakiest thing available here;
    /// the clamp and the sentinel are pinned in `ArticleReaderModelTests`, and
    /// that the line tracks the thumb is verified by hand.
    @MainActor
    func testReadingProgressMeterDoesNotDisplaceTheReadersBar() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(
            UITest.setProgressPlacement("Bottom", in: app),
            "Could not put the progress meter on the bar"
        )
        XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not open")

        // The overlay sits inside the same capsule as these. `isHittable` rather
        // than a frame check: it is what "the meter did not cover a control"
        // actually means, and it is the one that works on the Mac — `app.frame`
        // there is `(inf, inf, 0, 0)`, which contains nothing.
        for identifier in ["reader.bar.read", "reader.bar.fullText", "reader.bar.share"] {
            let element = UITest.element(identifier, in: app)
            XCTAssertTrue(element.exists, "\(identifier) went missing under the progress meter")
            XCTAssertTrue(
                element.isHittable,
                "\(identifier) is unreachable under the progress meter — frame \(element.frame)"
            )
        }

        let meter = UITest.element("reader.progress", in: app)
        if !meter.waitForExistence(timeout: 5) {
            // A window taller than the article has no progress to report, which
            // is the common case in a full-height Mac window.
            XCTAssertTrue(
                UITest.enlargeReaderTextToMaximum(in: app),
                "Could not grow the reader's text"
            )
        }
        XCTAssertTrue(
            meter.waitForExistence(timeout: 5),
            "The article scrolls but no progress meter was reported"
        )
        // It reports a position rather than being a bare decoration — the whole
        // reason it is an accessibility element and not `.accessibilityHidden`.
        //
        // The two platforms type that value differently and neither is wrong:
        // macOS hands back the `ProgressView`'s fraction as a number, iOS
        // formats it as a percentage string. Asserting either shape would pass
        // on one machine and fail on the other for no defect at all.
        switch meter.value {
        case let text as String:
            XCTAssertFalse(text.isEmpty, "The progress meter reports an empty value")
        case let number as NSNumber:
            XCTAssertTrue(
                (0...1).contains(number.doubleValue),
                "The progress meter reports \(number), which is not a fraction"
            )
        default:
            XCTFail("The progress meter carries no value for VoiceOver to read")
        }
    }

    /// Disabled draws no meter anywhere, and Top draws one above the article —
    /// Issue 31's other two options.
    ///
    /// **The text is grown before either assertion, and that is what makes them
    /// mean anything.** A missing element proves nothing in a window taller than
    /// the article, because there would be no meter either way; forcing the
    /// document past the viewport is what turns "absent" into "suppressed". The
    /// enlargement is a setting, so it survives the trip back through Settings
    /// and the second phase inherits a document that still scrolls.
    ///
    /// Disabled is checked with one query for both ends: `reader.progress` is
    /// the identifier for the top band and for the bar's overlay alike.
    ///
    /// **Top is pinned by position, not by existence.** The two placements draw
    /// the same element with the same identifier, so only where it lands tells
    /// them apart — hence the comparison against the bar rather than a second
    /// `exists`.
    @MainActor
    func testProgressMeterFollowsItsPlacementSetting() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(
            UITest.setProgressPlacement("Disabled", in: app),
            "Could not turn the progress meter off"
        )
        XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not open")
        XCTAssertTrue(
            UITest.enlargeReaderTextToMaximum(in: app),
            "Could not grow the reader's text"
        )

        let meter = UITest.element("reader.progress", in: app)
        XCTAssertFalse(
            meter.waitForExistence(timeout: 3),
            "The progress meter is drawn with the setting turned off"
        )
        // The bar it used to sit in is still whole. A disabled meter that took a
        // control with it would be a worse bug than the one it fixed.
        for identifier in ["reader.bar.read", "reader.bar.share"] {
            let element = UITest.element(identifier, in: app)
            XCTAssertTrue(element.exists, "\(identifier) went missing with the meter")
        }

        // Back out to Pane 2 before Settings: on a phone the gear is Pane 1's,
        // and the way back to it from an open reader is closing the reader.
        UITest.closeReader(in: app)
        XCTAssertTrue(
            UITest.setProgressPlacement("Top", in: app),
            "Could not put the progress meter back at the top"
        )
        XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not reopen")
        XCTAssertTrue(
            meter.waitForExistence(timeout: 10),
            "The article scrolls but the top placement drew no meter"
        )
        // iOS only, and not for want of trying on the Mac: AppKit reports this
        // element's frame as `(inf, inf, 0, 0)` — the same nothing `app.frame`
        // gives there, and the reason `LayoutTests` fences its own frame check —
        // so the comparison is vacuous rather than wrong. What macOS still
        // asserts is the pair above it: none when disabled, one when not.
        #if os(iOS)
        XCTAssertLessThan(
            meter.frame.maxY,
            UITest.element("reader.bar.read", in: app).frame.minY,
            "The top placement drew the meter down at the bar"
        )
        #endif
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
        firstRow.tapOrClick()

        // The body is a `WKWebView`, so its *content* isn't assertable on macOS
        // — AppKit reports empty labels for a rendered web document. Its
        // presence and its frame are. It stands in for the whole pane now that
        // the headline is inside that document rather than beside it.
        let body = UITest.element("reader.body", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 10), "Pane 3 did not appear")
        XCTAssertGreaterThan(body.frame.height, 100, "The reader's body has no height")

        // `.firstMatch`: a toolbar button's identifier matches both the button
        // and its image, and the plain subscript throws on two matches.
        let close = app.buttons["reader.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "The reader has no close button")
        close.tapOrClick()

        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Closing the reader did not return to Pane 2"
        )
        XCTAssertFalse(body.exists, "The reader is still on screen after closing it")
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
            row.tapOrClick()

            let title = UITest.element("reader.body", in: app)
            XCTAssertTrue(
                title.waitForExistence(timeout: 10),
                "The reader did not open on attempt \(attempt) — the already-selected row is inert"
            )

            let close = app.buttons["reader.close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 5), "No close button on attempt \(attempt)")
            close.tapOrClick()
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

        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()
        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 10),
            "The reader did not open"
        )
        // The column animates out, so this is a wait rather than a bare read.
        XCTAssertTrue(
            waitForSidebar(sidebar, toExist: false),
            "Pane 1 is still on screen with an article open"
        )

        app.buttons["reader.close"].firstMatch.tapOrClick()
        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Closing the reader did not return to Pane 2"
        )
        XCTAssertTrue(
            waitForSidebar(sidebar, toExist: true),
            "Pane 1 did not come back after the reader closed"
        )
    }

    /// A left-edge swipe out of the reader brings Pane 1 back, the same as the X.
    ///
    /// The swipe takes a different route to the reveal: it's started from the
    /// pop gesture's commit rather than from `path` (#125), so it needs its own
    /// coverage. iPad only. A collapsed split view has no Pane 1 to reveal, and
    /// macOS has no edge swipe.
    @MainActor
    func testSwipingOutOfTheReaderBringsTheSidebarBack() throws {
        try XCTSkipIf(UITest.isCompact, "A collapsed split view shows one pane at a time anyway")
        #if os(macOS)
        throw XCTSkip("macOS has no left-edge swipe")
        #else
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let sidebar = UITest.element("sidebar.root", in: app)
        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()
        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 10),
            "The reader did not open"
        )
        XCTAssertTrue(
            waitForSidebar(sidebar, toExist: false),
            "Pane 1 is still on screen with an article open"
        )

        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.5))

        // A short, slow swipe that is let go of snaps back. The reveal hangs
        // off the swipe committing, so a cancelled one must not bring Pane 1
        // out over an article that is still open.
        edge.press(
            forDuration: 0.05,
            thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)),
            withVelocity: .slow,
            thenHoldForDuration: 0.5
        )
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(
            UITest.element("reader.body", in: app).exists,
            "A cancelled swipe closed the reader"
        )
        XCTAssertFalse(sidebar.exists, "A cancelled swipe brought Pane 1 back")

        edge
            .press(
                forDuration: 0.05,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            )
        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "The swipe did not return to Pane 2"
        )
        XCTAssertTrue(
            waitForSidebar(sidebar, toExist: true),
            "Pane 1 did not come back after the swipe"
        )

        // The swipe sets `columnVisibility` from its own hook; opening the
        // next article must still move it back to `.detailOnly`.
        UITest.articleRows(in: app).element(boundBy: 1).tapOrClick()
        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 10),
            "The second reader did not open"
        )
        XCTAssertTrue(
            waitForSidebar(sidebar, toExist: false),
            "Pane 1 stayed on screen for the article opened after a swipe"
        )
        #endif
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
    ///
    /// Duplicated by: `ArticleListModelTests.stickyArticleSurvivesBeingRead` and
    /// `openingAnotherArticleClearsTheSticky`. Those pin the rule; this pins
    /// that Pane 2 renders what the rule produced.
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
    ///
    /// Duplicated by: `ArticleListModelTests.readFilterSelectsRows`. That sets
    /// `readFilter` on the model directly; this one goes through the filter
    /// control in the bar, which is the part that can come unbound.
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

        UITest.element("articles.bar.all", in: app).tapOrClick()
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
            app.navigationBars.buttons.element(boundBy: 0).tapOrClick()
            XCTAssertTrue(
                UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10),
                "Could not get back to Pane 1"
            )
        }

        let feedRow = UITest.element("sidebar.feed.feed/2", in: app)
        XCTAssertTrue(feedRow.waitForExistence(timeout: 10), "The fixture's second feed is missing")
        feedRow.tapOrClick()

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
    ///
    /// Duplicated by: `SidebarModelTests.unreadOnlyHidesReadRows`. That proves
    /// the rows are filtered; this proves Pane 1 re-reads them when Pane 2's
    /// filter changes, which is a cross-pane link no model test holds.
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
            UITest.element("sidebar.row.all", in: app).tapOrClick()
            XCTAssertTrue(
                UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
                "Could not get back to Pane 2"
            )
        }
        let showAll = UITest.element("articles.bar.all", in: app)
        XCTAssertTrue(showAll.waitForExistence(timeout: 10), "Pane 2's filter is missing")
        showAll.tapOrClick()

        if UITest.isCompact { returnToSidebar(in: app) }
        XCTAssertTrue(
            empty.waitForExistence(timeout: 10),
            "Show all left the empty category hidden"
        )
    }

    /// Issue #120: Pane 1's own toggle drives the same filter as Pane 2's bar,
    /// without opening a scope first. Watched the same way as the test above —
    /// `Empty Shelf` appears under show-all — and then followed into Pane 2,
    /// whose all button has to come back selected.
    ///
    /// iOS only, as the toggle is. macOS always has Pane 2's bar on screen.
    @MainActor
    func testSidebarToggleSwitchesTheReadFilter() throws {
        #if os(iOS)
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")
        if UITest.isCompact { returnToSidebar(in: app) }

        let empty = UITest.element("sidebar.category.user/-/label/Empty Shelf", in: app)
        XCTAssertFalse(empty.exists, "A category with nothing unread is in Pane 1 at launch")

        let toggle = app.buttons["sidebar.unreadOnly"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "Pane 1's filter toggle is missing")
        XCTAssertTrue(toggle.isSelected, "The toggle should start on: the fixture is unread-only")
        toggle.tapOrClick()

        XCTAssertTrue(empty.waitForExistence(timeout: 10), "The toggle left the empty category hidden")
        XCTAssertFalse(toggle.isSelected, "The toggle still reads as unread-only")

        if UITest.isCompact {
            UITest.element("sidebar.row.all", in: app).tapOrClick()
        }
        let showAll = UITest.element("articles.bar.all", in: app)
        XCTAssertTrue(showAll.waitForExistence(timeout: 10), "Pane 2's filter is missing")
        XCTAssertTrue(showAll.isSelected, "Pane 2 did not follow Pane 1's toggle")
        #else
        throw XCTSkip("The toggle is iOS only")
        #endif
    }

    /// A category with no feeds renders its empty state rather than the previous
    /// scope's rows. `Empty Shelf` exists in the fixture for the same reason the
    /// dev account has one.
    ///
    /// Duplicated by: `SidebarModelTests.emptyCategoryStillRenders`. That says
    /// the row builds with a zero count; this says selecting it actually
    /// re-scopes Pane 2 instead of leaving the previous scope's rows on screen.
    @MainActor
    func testEmptyCategoryShowsNoArticles() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        // Pane 1 hides what has nothing unread in it, and `Empty Shelf` has
        // nothing at all — the show-all filter is what puts it back on screen.
        let showAll = UITest.element("articles.bar.all", in: app)
        XCTAssertTrue(showAll.waitForExistence(timeout: 10), "Pane 2's filter is missing")
        showAll.tapOrClick()

        if UITest.isCompact { returnToSidebar(in: app) }

        let empty = UITest.element("sidebar.category.user/-/label/Empty Shelf", in: app)
        XCTAssertTrue(empty.waitForExistence(timeout: 10), "The empty category is missing from Pane 1")
        empty.tapOrClick()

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

    /// Mark-all-as-read asks first, and the question comes up over the bar's
    /// button rather than near the top of the screen (#126).
    ///
    /// Confirming it then marks the scope read, which disables the button.
    /// On the Mac the confirmation is centred over the window wherever it's
    /// attached, so the position check is skipped there; the screenshot is
    /// kept on every platform.
    @MainActor
    func testMarkAllConfirmationSitsByTheBarButton() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let markAll = UITest.element("articles.bar.markAllRead", in: app)
        XCTAssertTrue(markAll.waitForExistence(timeout: 10), "Pane 2's bar is missing")
        XCTAssertTrue(markAll.isEnabled, "The seeded scope should have something unread")
        markAll.tapOrClick()

        // The popover reports the identifier on the button and on its label,
        // so the query needs `firstMatch` to resolve a frame.
        let confirm = UITest.element("articles.markAllRead.confirm", in: app).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Mark all as read should ask first")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "mark-all-confirmation"
        attachment.lifetime = .keepAlways
        add(attachment)
        #if !os(macOS)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(
            confirm.frame.midY, window.midY,
            "The confirmation should sit by the bottom bar's button, not near the top"
        )
        #endif

        confirm.tapOrClick()
        let disabled = NSPredicate(format: "isEnabled == false")
        expectation(for: disabled, evaluatedWith: markAll)
        waitForExpectations(timeout: 10)
    }

    /// The reader's controls stay put while the article scrolls under them.
    ///
    /// This is the half of the header change that a UI test can still reach. The
    /// title block moved into the web document so it scrolls away, and the whole
    /// point of doing it that way was that the toolbar *doesn't* — getting out of
    /// an article and changing its text size must never need a scroll back to the
    /// top.
    ///
    /// **The headline's own wiring is no longer assertable here.** It is an
    /// `<a href>` inside a rendered document, and this file's other tests already
    /// note that AppKit reports nothing useful for one. `ReaderDocumentTests`
    /// covers it instead, against the emitted HTML.
    @MainActor
    func testReaderControlsStayPinnedWhileTheArticleScrolls() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()

        let body = UITest.element("reader.body", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 10), "Pane 3 did not appear")

        let close = app.buttons["reader.close"].firstMatch
        let typography = app.buttons["reader.typography"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "The reader has no close button")
        XCTAssertTrue(typography.exists, "The reader has no text-options button")

        body.swipeUp()
        body.swipeUp()

        XCTAssertTrue(close.exists, "Scrolling took the close button with it")
        XCTAssertTrue(close.isHittable, "The close button is on screen but unreachable")
        XCTAssertTrue(typography.exists, "Scrolling took the text-options button with it")
        XCTAssertTrue(typography.isHittable, "The text-options button is unreachable")
    }

    // MARK: - Helpers

    /// Pops back to Pane 1 on the phone, where the split is a stack.
    @MainActor
    private func returnToSidebar(in app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tapOrClick()
        XCTAssertTrue(
            UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10),
            "Could not get back to Pane 1"
        )
    }

    @MainActor
    private func openAndClose(_ rowID: String, in app: XCUIApplication) {
        let row = UITest.element(rowID, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Row \(rowID) is missing")
        row.tapOrClick()

        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 10),
            "The reader did not open on \(rowID)"
        )
        let close = app.buttons["reader.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "The reader has no close button")
        close.tapOrClick()
        XCTAssertTrue(
            UITest.element("articles.root", in: app).waitForExistence(timeout: 10),
            "Closing the reader did not return to Pane 2"
        )
    }
}
