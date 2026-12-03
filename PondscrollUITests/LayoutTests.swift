//
//  LayoutTests.swift
//  PondscrollUITests
//

import XCTest

/// The layout checks: the iPad rotation case that motivated Pondscroll, Dynamic
/// Type on the chrome, and light versus dark.
nonisolated final class LayoutTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        #if os(iOS)
        MainActor.assumeIsolated {
            XCUIDevice.shared.orientation = .portrait
        }
        #endif
    }

    // MARK: - The regression this project exists for

    /// Background, foreground, rotate — with an article open.
    ///
    /// This is the Reeder Classic bug: switching out of and back into the app
    /// with an article open squished the content to the left as if on an
    /// iPhone. The plan has it checked at Chunks 4, 6 and 10; this is the first
    /// time it is pinned by a committed test rather than a walkthrough.
    ///
    /// **Frames, never screenshots.** An XCUITest screenshot of a landscape
    /// device is captured unrotated with black margins down the sides, which
    /// reads exactly like the bug. `app.frame` flipping is the decisive signal,
    /// and the body's width against it is the decisive assertion.
    @MainActor
    func testIPadKeepsItsLayoutAcrossBackgroundAndRotation() throws {
        #if os(iOS)
        try XCTSkipUnless(UITest.isPad, "The rotation regression is an iPad one")

        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()
        let body = UITest.element("reader.body", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 10), "The reader did not open")

        let portrait = app.frame
        XCTAssertGreaterThan(portrait.height, portrait.width, "Expected to start in portrait")
        assertReaderFillsTheDetailColumn(app: app, body: body, stage: "portrait, before backgrounding")

        // Out and back in. This alone was enough to break Reeder Classic.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(body.waitForExistence(timeout: 10), "The reader is gone after foregrounding")
        assertReaderFillsTheDetailColumn(app: app, body: body, stage: "portrait, after foregrounding")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(
            waitForFrame(of: app, isLandscape: true),
            "The app never reported a landscape frame — was \(app.frame)"
        )
        XCTAssertTrue(body.waitForExistence(timeout: 10), "The reader is gone after rotating")
        assertReaderFillsTheDetailColumn(app: app, body: body, stage: "landscape")
        // Pane 1 is hidden on purpose while an article is open, so its absence
        // says nothing either way. What still has to be true is that the split
        // view is intact rather than collapsed to a stack: closing the reader
        // brings Pane 1 back beside Pane 2, and reopening the article lands in
        // a wide detail column rather than an iPhone-width one.
        app.buttons["reader.close"].firstMatch.tapOrClick()
        XCTAssertTrue(
            UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10),
            "The sidebar did not come back in landscape — the split view collapsed"
        )
        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()
        XCTAssertTrue(body.waitForExistence(timeout: 10), "The reader did not reopen in landscape")
        assertReaderFillsTheDetailColumn(app: app, body: body, stage: "landscape, reopened")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(
            waitForFrame(of: app, isLandscape: false),
            "The app never came back to portrait — was \(app.frame)"
        )
        assertReaderFillsTheDetailColumn(app: app, body: body, stage: "portrait, after rotating back")
        #else
        throw XCTSkip("iOS only")
        #endif
    }

    /// Rotating keeps the reader where they were in the article (#104).
    ///
    /// The bug: partway down an article, a turn to landscape landed at the
    /// bottom, and the turn back landed at the bottom again.
    ///
    /// **Asserted on the text at the top of the reader, not on the progress
    /// meter.** WebKit exposes the document's text to XCUITest on iOS, and the
    /// fixture numbers its paragraphs, so the test can ask what the reader
    /// would actually notice: is the same paragraph at the top, at about the
    /// same point in it? The meter is a fraction of the scrollable span, and
    /// the viewport is a much smaller share of that span in landscape than in
    /// portrait. On a Pro Max the meter moved eleven points while the top
    /// line stayed where it was.
    @MainActor
    func testRotatingKeepsTheReadingPosition() throws {
        #if os(iOS)
        // On an iPad the usual fixture is barely more than a screen even at
        // the largest text, so the first swipe reaches the end with paragraph
        // 1 still at the top (#121). Longer paragraphs give it the iPhone's
        // shape. The iPhone keeps the usual body.
        let app = UITest.launch(
            UITest.seeded,
            extra: UITest.isPad ? ["-PondscrollUITestLongParagraphs"] : []
        )
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not open")
        // Several screens per paragraph, so "where in the paragraph" carries
        // the position rather than only "which paragraph".
        XCTAssertTrue(UITest.enlargeReaderTextToMaximum(in: app), "Could not grow the reader's text")

        let body = UITest.element("reader.body", in: app)
        XCTAssertTrue(
            UITest.element("reader.progress", in: app).waitForExistence(timeout: 10),
            "The article doesn't scroll"
        )
        // Two slow swipes are about two thirds of the way in on an iPhone.
        // Three reach the end of the fixture, where there is nothing to lose.
        // On an iPad, two land within a few points of the end of paragraph 1
        // in the long fixture, either side of it from run to run, so it
        // swipes on until paragraph 1 has left the top (#121).
        for _ in 0..<2 { body.swipeUp(velocity: .slow) }
        var settled = settledTopLine(of: body, in: app)
        var extraSwipes = 0
        while settled?.paragraph == 1, extraSwipes < 3 {
            body.swipeUp(velocity: .slow)
            extraSwipes += 1
            settled = settledTopLine(of: body, in: app)
        }
        let before = try XCTUnwrap(settled, "No paragraph at the top of the reader")
        XCTAssertGreaterThan(before.paragraph, 1, "Expected to be mid-article, was at the top")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForFrame(of: app, isLandscape: true), "Never turned to landscape")
        let landscape = try XCTUnwrap(settledTopLine(of: body, in: app), "No paragraph after rotating")
        assertSamePlace(landscape, before, stage: "turning to landscape")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitForFrame(of: app, isLandscape: false), "Never turned back to portrait")
        let after = try XCTUnwrap(settledTopLine(of: body, in: app), "No paragraph after rotating back")
        assertSamePlace(after, before, stage: "turning back to portrait")
        #else
        throw XCTSkip("iOS only")
        #endif
    }

    /// The fixture paragraph under the reader's top edge, and how far down it
    /// that edge falls, 0…1.
    private struct TopLine: Equatable {
        let paragraph: Int
        let depth: Double
    }

    @MainActor
    private func topLine(of body: XCUIElement, in app: XCUIApplication) -> TopLine? {
        let top = body.frame.minY
        let texts = app.webViews.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH 'Fixture paragraph '"))
            .allElementsBoundByIndex
        for text in texts {
            let frame = text.frame
            guard frame.maxY > top + 1, frame.height > 0 else { continue }
            let words = text.label.split(separator: " ")
            guard words.count > 2, let number = Int(words[2]) else { return nil }
            return TopLine(paragraph: number, depth: max(0, Double((top - frame.minY) / frame.height)))
        }
        return nil
    }

    /// Read until two readings half a second apart agree. A rotation animates,
    /// and the reader holds its place for a second after that, so a reading
    /// taken mid-turn is neither the old place nor the new one.
    @MainActor
    private func settledTopLine(of body: XCUIElement, in app: XCUIApplication) -> TopLine? {
        func rounded(_ line: TopLine?) -> TopLine? {
            line.map { TopLine(paragraph: $0.paragraph, depth: ($0.depth * 50).rounded() / 50) }
        }
        Thread.sleep(forTimeInterval: 1)
        var last = rounded(topLine(of: body, in: app))
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval: 0.5)
            let now = rounded(topLine(of: body, in: app))
            if now == last, now != nil { return now }
            last = now
        }
        return last
    }

    /// Within a fifth of a paragraph. A paragraph reflows to a different
    /// height in landscape, so the line breaks don't map exactly, but #104
    /// moved the reader by whole paragraphs and #112 by half of one.
    ///
    /// **Measured across a paragraph boundary.** The end of one paragraph
    /// and the start of the next are the same line: "paragraph 2 at 100%"
    /// against "paragraph 3 at 0%" is the reader in the same place. Two slow
    /// swipes don't land at the same point every run, and comparing paragraph
    /// numbers exactly failed whenever they stopped near the end of one.
    @MainActor
    private func assertSamePlace(_ now: TopLine, _ before: TopLine, stage: String) {
        let message = "\(stage) moved the top of the reader from paragraph \(before.paragraph) "
            + "at \(Int(before.depth * 100))% to paragraph \(now.paragraph) at \(Int(now.depth * 100))%"
        let distance: Double
        switch now.paragraph - before.paragraph {
        case 0: distance = abs(now.depth - before.depth)
        case 1: distance = (1 - before.depth) + now.depth
        case -1: distance = (1 - now.depth) + before.depth
        default: distance = .infinity
        }
        XCTAssertLessThanOrEqual(distance, 0.2, message)
    }

    /// The bug's signature is the body laid out at roughly iPhone width inside
    /// an iPad window, so the assertion is a fraction rather than a number:
    /// a healthy detail column is about 70% of the window, and the squished one
    /// was about 30%.
    @MainActor
    private func assertReaderFillsTheDetailColumn(
        app: XCUIApplication,
        body: XCUIElement,
        stage: String
    ) {
        let window = app.frame
        let fraction = body.frame.width / window.width
        if fraction <= 0.5 {
            UITest.dumpScreenshot("rotation-\(stage.replacingOccurrences(of: " ", with: "-"))")
        }
        XCTAssertGreaterThan(
            fraction,
            0.5,
            "\(stage): the reader is \(Int(fraction * 100))% of the window wide "
            + "(body \(body.frame), window \(window)) — that is the squished layout"
        )
    }

    @MainActor
    private func waitForFrame(of app: XCUIApplication, isLandscape: Bool) -> Bool {
        for _ in 0..<40 {
            let frame = app.frame
            if (frame.width > frame.height) == isLandscape { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    // MARK: - Dynamic Type

    /// Every bar control survives the largest accessibility text size.
    ///
    /// The article body is rendered by `WKWebView` and doesn't see Dynamic Type
    /// at all — which is exactly why its size is a user setting — but all three
    /// bars are native SwiftUI and do. What breaks at AX5 is chrome running out
    /// of the window, so the assertion is containment rather than existence:
    /// an element can be present in the tree and still be off the screen, which
    /// is precisely the shape of the macOS defect Chunk 6 found.
    @MainActor
    func testBarsSurviveTheLargestTextSize() throws {
        #if os(iOS)
        let app = UITest.launch(
            UITest.seeded,
            extra: [
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityXXXL"
            ]
        )
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        for identifier in ["articles.bar.markAllRead", "articles.bar.unread",
                           "articles.bar.all", "articles.bar.search"] {
            assertOnScreen(identifier, in: app, context: "Pane 2's bar at AX5")
        }

        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()
        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 10),
            "The reader did not open"
        )

        // The reader's bar has two shapes — four controls where Apple
        // Intelligence is available, three where it isn't — so the summarize
        // button is checked only when it is there. A committed test that
        // assumed either count would be wrong on the other machine.
        for identifier in ["reader.bar.read", "reader.bar.fullText",
                           "reader.bar.share"] {
            assertOnScreen(identifier, in: app, context: "the reader's bar at AX5")
        }
        let summarize = UITest.element("reader.bar.summarize", in: app)
        if summarize.exists {
            assertOnScreen("reader.bar.summarize", in: app, context: "the reader's bar at AX5")
        }

        // Pane 1's toolbar is the third bar.
        app.navigationBars.buttons.element(boundBy: 0).tapOrClick()
        if UITest.isCompact {
            app.navigationBars.buttons.element(boundBy: 0).tapOrClick()
        }
        XCTAssertTrue(
            UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10),
            "Could not get back to Pane 1"
        )
        for identifier in ["sidebar.settings", "sidebar.unreadOnly", "sidebar.refresh"] {
            let element = app.buttons[identifier].firstMatch
            XCTAssertTrue(element.exists, "\(identifier) is missing from Pane 1's toolbar at AX5")
            XCTAssertTrue(
                app.frame.contains(element.frame),
                "\(identifier) is outside the window at AX5: \(element.frame) in \(app.frame)"
            )
        }
        #else
        throw XCTSkip("macOS has no Dynamic Type")
        #endif
    }

    @MainActor
    private func assertOnScreen(_ identifier: String, in app: XCUIApplication, context: String) {
        let element = UITest.element(identifier, in: app)
        XCTAssertTrue(element.exists, "\(identifier) is missing from \(context)")
        guard element.exists else { return }
        XCTAssertTrue(
            element.isHittable,
            "\(identifier) is present but unreachable in \(context) — frame \(element.frame)"
        )
        XCTAssertTrue(
            app.frame.contains(element.frame),
            "\(identifier) is outside the window in \(context): \(element.frame) in \(app.frame)"
        )
    }

    /// The summary sheet at the largest accessibility text size.
    ///
    /// The one screen in Pondscroll where generated text of unknown length
    /// meets a scaling font: the article body is rendered by WebKit and never
    /// sees Dynamic Type, but this sheet is native SwiftUI and does. A summary
    /// that measured 262 points at the default size measured 3 163 at AX5, so
    /// "does it still fit" is a real question rather than a formality.
    ///
    /// Skipped where Apple Intelligence is unavailable, which is also the
    /// machine where the bar has four controls instead of five.
    @MainActor
    func testSummarySheetIsUsableAtTheLargestTextSize() throws {
        #if os(iOS)
        let app = UITest.launch(
            UITest.seeded,
            extra: [
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityXXXL"
            ]
        )
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()
        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 15),
            "The reader did not open"
        )

        let summarize = UITest.element("reader.bar.summarize", in: app)
        try XCTSkipUnless(summarize.exists, "Apple Intelligence is unavailable on this machine")
        try XCTSkipUnless(summarize.isEnabled, "This article is over the summarization threshold")
        summarize.tapOrClick()

        let done = app.buttons["summary.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), "The summary sheet never appeared")
        // Done sits in the sheet's navigation bar and must not move with the
        // text however long it gets.
        XCTAssertTrue(done.isHittable, "Done is unreachable at AX5")

        // Poll on `isEnabled`, never on text: regenerate is disabled for
        // exactly as long as generation runs, and AppKit reports an empty label
        // for a `Text` in a sheet. Chunk 9 lost a walkthrough to waiting on a
        // status string that is always empty on the Mac.
        let regenerate = UITest.element("summary.regenerate", in: app)
        XCTAssertTrue(regenerate.waitForExistence(timeout: 20), "No regenerate button")
        var finished = false
        for _ in 0..<120 where !finished {
            if regenerate.isEnabled { finished = true; break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(finished, "The summary never finished generating")

        let text = UITest.element("summary.text", in: app)
        XCTAssertTrue(text.exists, "The summary rendered nothing")
        XCTAssertGreaterThan(text.frame.height, 0, "The summary has no height")

        // The sheet scrolls, so the button below a very long summary is reached
        // rather than lost — but it does have to be reachable.
        // The loop stops on exactly what the assertions below demand, which it
        // used to not: it scrolled until `isHittable` and then asserted
        // containment as well. `isHittable` is satisfied once the button's
        // centre is on screen, so the loop could stop with the bottom of a
        // 119pt AX5 button still under the fold — and the assertion then failed
        // by the 40pt that one more scroll would have fixed. It looked
        // intermittent because the summary's length decides how far the sheet
        // has to travel, and the model writes a different one every run.
        let sheet = app.scrollViews.firstMatch
        let isSettled = { regenerate.isHittable && app.frame.contains(regenerate.frame) }
        for _ in 0..<20 where !isSettled() {
            UITest.scroll(sheet.exists ? sheet : app, towardsEnd: true)
        }
        // Exhausting the scrolls means the button never came fully on screen,
        // which is the AX5 layout defect this test exists to catch rather than
        // a scroll that stopped early.
        if !isSettled() { UITest.dumpScreenshot("summary-ax5") }
        XCTAssertTrue(
            regenerate.isHittable,
            "Regenerate can't be reached at AX5 even after scrolling to the end"
        )
        XCTAssertTrue(
            app.frame.contains(regenerate.frame),
            "Regenerate is outside the window at AX5: \(regenerate.frame) in \(app.frame)"
        )
        #else
        throw XCTSkip("macOS has no Dynamic Type")
        #endif
    }

    // MARK: - Light and dark

    /// The theme picker actually changes what is on screen, in both directions.
    ///
    /// Measured, because nothing about a colour reaches the accessibility tree:
    /// the app's own screenshot drawn into a 1×1 context gives a mean
    /// brightness, and light-versus-dark becomes a number. Both readings are
    /// taken of the same screen, one after the other in one launch, so nothing
    /// but the theme differs between them.
    @MainActor
    func testThemeSwitchesBetweenLightAndDark() throws {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let dark = try brightness(after: "Dark", in: app)
        let light = try brightness(after: "Light", in: app)

        XCTAssertGreaterThan(
            light,
            dark + 0.1,
            "Light (\(String(format: "%.3f", light))) is not meaningfully brighter than "
            + "dark (\(String(format: "%.3f", dark))) — the theme setting isn't reaching the app"
        )
    }

    /// The reader draws its article in both themes, not just the right colour.
    ///
    /// The brightness tests above can't see this: a reader that paints nothing
    /// in dark mode is one flat dark colour, which measures as "dark" and
    /// passes (#99). Two things a blank page can't fake instead:
    ///
    /// - **Ink.** Enough of the reader's pixels stand out from its background
    ///   to be text. A blank page has none at all; the fixture article fills
    ///   the screen with paragraphs, so this has a wide margin either way.
    /// - **The document.** On iOS the first fixture paragraph is in the web
    ///   view's accessibility tree, so the ink is the article and not, say, an
    ///   error message. macOS doesn't expose a rendered document's text to
    ///   XCUITest, so the Mac checks ink alone.
    ///
    /// Dark first, because that's the case #99 was about, and both in one
    /// launch so nothing but the theme differs between them.
    @MainActor
    func testReaderDrawsTheArticleInBothThemes() throws {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        for theme in ["Dark", "Light"] {
            XCTAssertTrue(UITest.chooseTheme(theme, in: app), "Could not choose the \(theme) theme")
            XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not come back after Settings")
            XCTAssertTrue(UITest.openFirstArticle(in: app), "The reader did not open in \(theme)")

            #if os(iOS)
            let paragraph = app.webViews.staticTexts
                .matching(NSPredicate(format: "label BEGINSWITH %@", "Fixture paragraph 1"))
                .firstMatch
            XCTAssertTrue(
                paragraph.waitForExistence(timeout: 10),
                "The article's text never reached the web view in \(theme)"
            )
            #endif

            // The document paints a while after it loads, and on a loaded
            // parallel clone that can be seconds. Waited for, not paused for,
            // so a slow paint isn't mistaken for a blank page.
            let ink = UITest.waitForReaderToDraw(in: app, above: 0.01, timeout: 30)
            print("[UITest] reader ink with \(theme): \(String(format: "%.3f", ink))")
            XCTAssertGreaterThan(
                ink,
                0.01,
                "The reader is blank in \(theme): \(String(format: "%.4f", ink)) of it is drawn on"
            )

            XCTAssertTrue(UITest.closeReader(in: app), "The reader did not close")
        }
    }

    /// A theme chosen in Settings survives a relaunch.
    ///
    /// The second launch carries `-PondscrollUITestKeepSettings`, which is what
    /// stops the scratch defaults suite being wiped. Without it every launch
    /// starts clean and a persistence test could never fail.
    @MainActor
    func testThemeSurvivesRelaunch() throws {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let dark = try brightness(after: "Dark", in: app)
        app.terminate()

        let relaunched = UITest.launch(UITest.seeded, extra: [UITest.keepSettings])
        XCTAssertTrue(UITest.openArticleList(in: relaunched), "Pane 2 did not appear on relaunch")
        XCTAssertTrue(UITest.waitForSeededRows(in: relaunched), "The fixture seeded no rows")

        let afterRelaunch = try XCTUnwrap(
            UITest.meanBrightness(of: relaunched),
            "Could not measure the relaunched app"
        )
        XCTAssertLessThan(
            afterRelaunch,
            dark + 0.1,
            "The app came back light after being set to dark — the theme didn't persist"
        )
    }

    // MARK: - Build stamp

    /// The version is readable in Settings, and only there.
    ///
    /// The sidebar used to carry a floating build stamp too; Issue 107 took it
    /// out before the App Store release. The absence is checked so it doesn't
    /// creep back, and Settings remains the place to quote a build from.
    @MainActor
    func testVersionIsVisibleInSettingsAndNotInTheSidebar() throws {
        let app = UITest.launch(UITest.seeded)

        XCTAssertTrue(
            UITest.element("sidebar.root", in: app).waitForExistence(timeout: 20),
            "Pane 1 never appeared"
        )
        XCTAssertFalse(
            UITest.element("sidebar.version", in: app).exists,
            "The floating version stamp is back in the sidebar"
        )

        XCTAssertTrue(UITest.openSettings(in: app), "Settings did not open")
        XCTAssertTrue(
            UITest.scrollTo("settings.about.version", in: app),
            "The About section's version row never appeared"
        )
        // Scrolled to rather than merely queried: a `Form` is lazy, so the row
        // under the one that stopped the scroll may not exist yet. It read as a
        // missing build number on the iPad the day Issue 31 added a row above
        // this section and moved where the scroll came to rest.
        XCTAssertTrue(
            UITest.scrollTo("settings.about.build", in: app),
            "Settings shows a version but no build number"
        )

        // A placeholder here means the build settings didn't reach Info.plist,
        // which is the failure this whole feature is meant to make visible.
        let version = UITest.element("settings.about.version", in: app)
        let shown = version.label + ((version.value as? String) ?? "")
        XCTAssertFalse(shown.isEmpty, "The version row is empty")
        XCTAssertFalse(shown.contains("—"), "Settings reports no marketing version")
    }

    /// The feedback and website links open other apps, so this stops at their
    /// being there. The licence is shown in-app and is read back in full.
    @MainActor
    func testAboutOffersContactDetailsAndTheLicence() throws {
        let app = UITest.launch(UITest.seeded)

        XCTAssertTrue(UITest.openSettings(in: app), "Settings did not open")
        XCTAssertTrue(
            UITest.scrollTo("settings.about.feedback", in: app),
            "About has no way to send feedback"
        )
        XCTAssertTrue(
            UITest.scrollTo("settings.about.help", in: app),
            "About has no link to the help page"
        )
        XCTAssertTrue(
            UITest.scrollTo("settings.about.website", in: app),
            "About has no link to the website"
        )
        XCTAssertTrue(
            UITest.scrollTo("settings.about.privacy", in: app),
            "About has no link to the privacy policy, which App Review requires"
        )
        XCTAssertTrue(
            UITest.scrollTo("settings.about.acknowledgements", in: app),
            "About has no acknowledgements row"
        )

        UITest.element("settings.about.acknowledgements", in: app).tapOrClick()
        let license = UITest.element("settings.acknowledgements.license", in: app)
        XCTAssertTrue(license.waitForExistence(timeout: 10), "The licence sheet did not open")
        let text = license.label + ((license.value as? String) ?? "")
        XCTAssertTrue(text.contains("Apache License"), "The sheet doesn't show the licence text")

        UITest.element("settings.acknowledgements.done", in: app).tapOrClick()
        XCTAssertTrue(
            UITest.element("settings.about.acknowledgements", in: app).waitForExistence(timeout: 10),
            "Done did not return to Settings"
        )
    }

    /// Picks a theme in Settings, closes it, and measures.
    @MainActor
    private func brightness(after theme: String, in app: XCUIApplication) throws -> Double {
        XCTAssertTrue(UITest.chooseTheme(theme, in: app), "Could not choose the \(theme) theme")

        // The window redraws asynchronously; a measurement taken in the same
        // run loop turn reads the old theme.
        Thread.sleep(forTimeInterval: 1.5)
        let value = try XCTUnwrap(
            UITest.meanBrightness(of: app),
            "Could not measure the app after choosing \(theme)"
        )
        print("[UITest] mean brightness with \(theme): \(String(format: "%.3f", value))")
        return value
    }
}
