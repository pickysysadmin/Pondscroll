//
//  UITestSupport.swift
//  PondscrollUITests
//

import XCTest
#if canImport(UIKit)
import UIKit
#endif

/// Shared launch and query helpers for the whole UI-test target.
///
/// **Where the articles come from.** Every test here launches with
/// `-PondscrollUITesting` — in-memory container, no account, no launch sync —
/// and the ones that need something to open add `-PondscrollUITestFixture`,
/// which seeds a deterministic corpus through the app's own DTO-mapping path.
/// No test in this target touches the network or the shared dev account, so the
/// target stays parallelizable and a fresh clone runs it offline.
///
/// The rejected alternative was making this target serial and pointing it at
/// `rss.pickysysadmin.ca` the way `PondscrollTests` does. See `UITestFixture` in the app
/// target for why.
enum UITest {

    static let base = ["-PondscrollUITesting"]
    static let seeded = base + ["-PondscrollUITestFixture"]
    /// Second launch of a persistence test: keeps what the first one wrote.
    static let keepSettings = "-PondscrollUITestKeepSettings"
    /// Gives the fake tip store something to sell.
    static let tipOffers = "-PondscrollUITestTipOffers"
    /// Brings up the fresh-install sign-in sheet.
    static let needsAccount = "-PondscrollUITestNeedsAccount"

    /// The corpus's shape, mirrored from `UITestFixture`. The two are pinned
    /// against each other by `FixtureTests.testFixtureSeedsWhatItClaims`, so a
    /// change on one side fails loudly rather than skewing every assertion.
    enum Fixture {
        static let daysCovered = 10
        static let articlesPerDay = 12
        static let articleCount = daysCovered * articlesPerDay
        static let readArticleCount = 12
        static let unreadArticleCount = articleCount - readArticleCount
        static let feedCount = 5
        /// `Empty Shelf` has no feeds; the other two do.
        static let categoryCount = 3
    }

    // MARK: - Launch

    @MainActor
    static func launch(_ arguments: [String] = base, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += arguments + extra
        app.launch()
        return app
    }

    /// iPhone collapses the split into a stack, so only one column is on screen
    /// at a time. iPad and Mac show both.
    @MainActor
    static var isCompact: Bool {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    @MainActor
    static var isPad: Bool {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    // MARK: - Queries

    /// `descendants(matching: .any)`, always.
    ///
    /// A plain `app.buttons[…]` misses a control whose element type changes with
    /// state — Chunk 8's full-text control is a `Button` with no service
    /// configured and something else with one, and AppKit exposes those as
    /// different types.
    @MainActor
    static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    /// Everything whose identifier starts with a prefix, in tree order.
    ///
    /// Article rows carry the article's long-form id, so a test that wants "the
    /// first row" asks for it this way rather than transcribing hex.
    @MainActor
    static func elements(
        startingWith prefix: String,
        in app: XCUIApplication
    ) -> XCUIElementQuery {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    @MainActor
    static func articleRows(in app: XCUIApplication) -> XCUIElementQuery {
        elements(startingWith: "articles.row.", in: app)
    }

    // MARK: - Navigation

    /// Gets Pane 2 on screen from a launch, whichever platform this is.
    ///
    /// The phone starts on Pane 1 with nothing pushed — `RootView` launches with
    /// a nil selection on purpose — so it needs one tap; the iPad and the Mac
    /// already show the detail column.
    /// **A relaunch may land inside the reader now**, because Pondscroll puts
    /// back what was on screen — see `ReadingSession`. This closes a reader it
    /// finds, but it can't be relied on to find one: Pane 2 is on screen briefly
    /// before the restore pushes the reader, and a look in that moment returns
    /// true with the reader still on its way (#96). A test relaunching with an
    /// article open should wait for `reader.body` instead of calling this.
    @discardableResult
    @MainActor
    static func openArticleList(in app: XCUIApplication) -> Bool {
        let list = element("articles.root", in: app)
        let sidebar = element("sidebar.root", in: app)

        // Whichever pane the launch settles on. Waiting on Pane 1 alone is
        // wrong now: a restored scope opens a phone straight into Pane 2, and a
        // restored article into Pane 3, and in both of those Pane 1 is off
        // screen entirely.
        let anyPane = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier IN {'articles.root', 'sidebar.root', 'reader.body'}"
            )
        )
        guard anyPane.firstMatch.waitForExistence(timeout: 20) else { return false }

        if list.exists { return true }

        if element("reader.body", in: app).exists {
            guard closeReader(in: app) else { return false }
            if list.waitForExistence(timeout: 10) { return true }
        }

        if isCompact {
            guard sidebar.waitForExistence(timeout: 10) else { return false }
            let unread = element("sidebar.row.all", in: app)
            guard unread.waitForExistence(timeout: 10) else { return false }
            unread.tapOrClick()
        }
        return list.waitForExistence(timeout: 10)
    }

    /// Closes the reader if it is open. False when there was none to close.
    @discardableResult
    @MainActor
    static func closeReader(in app: XCUIApplication) -> Bool {
        let close = app.buttons["reader.close"].firstMatch
        guard close.waitForExistence(timeout: 10) else { return false }
        close.tapOrClick()
        return true
    }

    /// Waits until the seeded rows are actually in the list.
    ///
    /// A `List` is lazy, so this is "the first screenful exists", not "all 120
    /// do" — which is the only thing any platform will report.
    @MainActor
    static func waitForSeededRows(in app: XCUIApplication, timeout: TimeInterval = 20) -> Bool {
        let firstRow = articleRows(in: app).firstMatch
        return firstRow.waitForExistence(timeout: timeout)
    }

    /// One scroll gesture, in whatever form this platform has one.
    ///
    /// `swipeUp()` on the application element is fine on iOS and fails outright
    /// on macOS — "Unable to find hit point for Application" — because an
    /// AppKit application isn't a thing you can put a finger on. AppKit gets
    /// `scroll(byDeltaX:deltaY:)` on a scroll view instead.
    ///
    /// `towardsEnd` moves *through* the content, which is a swipe up on iOS and
    /// a negative wheel delta on macOS.
    @MainActor
    static func scroll(_ element: XCUIElement, towardsEnd: Bool) {
        #if os(macOS)
        element.scroll(byDeltaX: 0, deltaY: towardsEnd ? -180 : 180)
        #else
        if towardsEnd { element.swipeUp() } else { element.swipeDown() }
        #endif
    }

    /// The scrollable things on screen, most likely first.
    ///
    /// macOS may have two windows open at once — the main one and the `Settings`
    /// scene — and which of their scroll views comes back first isn't
    /// something a test can assume, so a search scrolls all of them. Scrolling
    /// a background window's list costs nothing.
    @MainActor
    private static func scrollables(in app: XCUIApplication) -> [XCUIElement] {
        #if os(macOS)
        let views = app.scrollViews.allElementsBoundByIndex
        return views.isEmpty ? app.tables.allElementsBoundByIndex : views
        #else
        return [app]
        #endif
    }

    /// Scrolls until an identifier resolves, or gives up.
    ///
    /// A `Form` and a `List` are both lazy in *both* directions: a row outside
    /// the fold doesn't exist rather than being merely offscreen. Searches down
    /// first, then back up past the start, because Settings' sections sit on
    /// both sides of the initial viewport — Chunk 8's Full Text section is
    /// above the services section, and a search that only went one way found
    /// one and lost the other.
    @MainActor
    static func scrollTo(
        _ identifier: String,
        in app: XCUIApplication,
        attempts: Int = 8
    ) -> Bool {
        let target = element(identifier, in: app)
        if target.exists { return true }

        for towardsEnd in [true, false] {
            for _ in 0..<(towardsEnd ? attempts : attempts * 2) {
                for scrollable in scrollables(in: app) {
                    scroll(scrollable, towardsEnd: towardsEnd)
                }
                if target.exists { return true }
            }
        }
        return target.exists
    }

    /// Opens the reader on the first seeded row.
    @discardableResult
    @MainActor
    static func openFirstArticle(in app: XCUIApplication) -> Bool {
        guard waitForSeededRows(in: app) else { return false }
        articleRows(in: app).element(boundBy: 0).tapOrClick()
        // The body, not the headline: the headline is inside the web document
        // now, and XCUITest can't see into a rendered one on macOS.
        return element("reader.body", in: app).waitForExistence(timeout: 10)
    }

    /// Opens a typography popover by its toolbar or bar button.
    ///
    /// `.firstMatch` for the same reason `openSettings` uses it: a toolbar
    /// button's identifier matches both the button and its image.
    @discardableResult
    @MainActor
    static func openTypography(
        _ identifier: String,
        in app: XCUIApplication,
        expecting control: String
    ) -> Bool {
        let button = app.buttons[identifier].firstMatch
        guard button.waitForExistence(timeout: 10) else { return false }
        button.tapOrClick()
        return element(control, in: app).waitForExistence(timeout: 10)
    }

    /// Closes an open popover and waits until it is really gone.
    ///
    /// `control` is any identifier inside it; the wait is on that disappearing,
    /// because a popover that is still up swallows the next tap and the failure
    /// surfaces as an unhittable row somewhere else entirely.
    ///
    /// The iOS gesture addresses the dismiss region by name rather than by
    /// coordinate. A fixed normalized point was what this used to do, and it
    /// worked only where nothing else was drawn on top of it: over the reader
    /// the tap landed in `reader.body`'s `WKWebView`, which took it, so the
    /// popover stayed up. That path is only reachable when the reader's
    /// progress meter is slow enough to miss its wait, which is why it went
    /// unseen outside a loaded parallel clone.
    @discardableResult
    @MainActor
    static func dismissPopover(_ control: String, in app: XCUIApplication) -> Bool {
        let target = element(control, in: app)
        for _ in 0..<3 {
            guard target.exists else { return true }
            #if os(macOS)
            app.typeKey(.escape, modifierFlags: [])
            #else
            // UIKit puts a full-screen dismiss region behind every popover, and
            // tapping it is the only gesture that reliably closes one. The old
            // approach — a tap at a fixed normalized point — assumed that region
            // was the topmost thing at those coordinates. Over the reader it
            // isn't: `reader.body` is a `WKWebView` that takes the tap instead,
            // so the popover stayed up and every caller over the reader failed.
            let dismissRegion = app.otherElements["PopoverDismissRegion"]
            if dismissRegion.exists {
                dismissRegion.tapOrClick()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            }
            #endif
            if target.waitForNonExistence(timeout: 2) { return true }
        }
        return !target.exists
    }

    // MARK: - Settings

    /// Opens Settings, whichever way this platform presents it.
    ///
    /// iOS puts a gear in Pane 1's toolbar and presents a sheet; macOS draws no
    /// gear at all — `ToolbarItem(placement: .navigation)` resolves into the
    /// unified window toolbar beside Pane 2's title — and gets a `Settings`
    /// scene on ⌘, instead.
    @discardableResult
    @MainActor
    static func openSettings(in app: XCUIApplication) -> Bool {
        #if os(macOS)
        app.typeKey(",", modifierFlags: .command)
        #else
        // Pane 1 has to be on screen for its toolbar to be, and on the phone
        // that may mean coming back from Pane 2.
        if isCompact, !element("sidebar.root", in: app).exists {
            app.navigationBars.buttons.element(boundBy: 0).tapOrClick()
        }
        // `.firstMatch`: a toolbar button's identifier matches both the button
        // and its image.
        let gear = app.buttons["sidebar.settings"].firstMatch
        guard gear.waitForExistence(timeout: 10) else { return false }
        gear.tapOrClick()
        #endif
        return element("settings.root", in: app).waitForExistence(timeout: 10)
    }

    /// Closes Settings and waits for the app proper to be back.
    ///
    /// macOS closes the Settings *window* by its own close button rather than
    /// with ⌘W: ⌘W closes whichever window is key, and a mistimed one closed the
    /// main window instead — after which the app relaunches with no windows and
    /// every query comes back empty.
    @discardableResult
    @MainActor
    static func closeSettings(in app: XCUIApplication) -> Bool {
        #if os(macOS)
        let window = app.windows["Settings"]
        if window.exists {
            window.buttons[XCUIIdentifierCloseWindow].click()
        }
        #else
        let done = app.buttons["settings.done"].firstMatch
        if done.exists { done.tapOrClick() }
        #endif
        return element("sidebar.root", in: app).waitForExistence(timeout: 10)
            || element("articles.root", in: app).waitForExistence(timeout: 10)
    }

    /// Picks a progress-meter placement by the name on its segment, and leaves
    /// Pane 2 on screen.
    ///
    /// Opening Settings to set this rather than seeding a default: the scratch
    /// defaults suite is wiped on every launch that doesn't pass
    /// `keepSettings`, so the picker is the only way in — and driving it is
    /// worth something on its own, since it is the control the issue asked for.
    ///
    /// **It ends on the article list rather than wherever Settings left it.** On
    /// a phone `openSettings` has to walk back to Pane 1 to reach the gear, so
    /// closing Settings lands on the sidebar and the caller's next
    /// `openFirstArticle` finds no rows — which is exactly how both callers
    /// failed the first time this was written.
    @discardableResult
    @MainActor
    static func setProgressPlacement(_ name: String, in app: XCUIApplication) -> Bool {
        guard openSettings(in: app),
              scrollTo("settings.reading.progressPlacement", in: app) else { return false }
        let segment = element("settings.reading.progressPlacement", in: app)
            .descendants(matching: .any)[name].firstMatch
        guard segment.waitForExistence(timeout: 5) else { return false }
        segment.tapOrClick()
        return closeSettings(in: app) && openArticleList(in: app)
    }

    /// Picks an App Theme by the name on its segment ("Automatic", "Light",
    /// "Dark") and closes Settings.
    ///
    /// **It leaves the caller wherever closing Settings lands** — on a phone
    /// that is Pane 1, since `openSettings` walks back there for the gear. A
    /// caller that wants the article list next calls `openArticleList`; the
    /// store screenshots want a particular folder instead, which is why this
    /// doesn't pick one for them.
    @discardableResult
    @MainActor
    static func chooseTheme(_ name: String, in app: XCUIApplication) -> Bool {
        guard openSettings(in: app),
              scrollTo("settings.appearance.theme", in: app) else { return false }
        let segment = element("settings.appearance.theme", in: app)
            .descendants(matching: .any)[name].firstMatch
        guard segment.waitForExistence(timeout: 5) else { return false }
        segment.tapOrClick()
        return closeSettings(in: app)
    }

    /// Grows the reader's text until it can grow no further.
    ///
    /// The article has to be taller than the window before anything about the
    /// progress meter means anything — the fixture body scrolls on an iPhone and
    /// very often does not in a full-height Mac window, and a meter that is
    /// correctly absent proves nothing either way. Growing the text through the
    /// reader's own control is the honest way to force the document past the
    /// viewport without touching the fixture, and it exercises the reflow path
    /// at the same time: a font change moves `scrollHeight` without producing a
    /// single scroll event for the script to hear.
    ///
    /// **Capped.** Every pass costs an accessibility query and a `WKWebView`
    /// restyle, so on a loaded parallel clone an unbounded loop is how a
    /// 25-second test becomes a 78-second one. The range holds far fewer steps
    /// than the cap; it only stops a stuck `isEnabled` from spinning.
    @discardableResult
    @MainActor
    static func enlargeReaderTextToMaximum(in app: XCUIApplication) -> Bool {
        guard openTypography("reader.typography", in: app, expecting: "reader.type.larger") else {
            return false
        }
        let larger = element("reader.type.larger", in: app)
        var enlargements = 0
        while larger.isEnabled, enlargements < 20 {
            larger.tapOrClick()
            enlargements += 1
        }
        return dismissPopover("reader.type.larger", in: app)
    }

    // MARK: - Diagnosis

    /// Writes a screenshot to `NSTemporaryDirectory()` and returns its path.
    ///
    /// Four chunks running, this has been the fastest way to settle "is the
    /// layout really broken?" — reach for it early. Needs no permission the
    /// runner hasn't already got, which is what makes it work where a shell
    /// screen capture doesn't.
    @MainActor
    @discardableResult
    static func dumpScreenshot(_ name: String) -> String? {
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pondscroll-\(name).png")
        do {
            try data.write(to: url)
            print("[UITest] screenshot: \(url.path)")
            return url.path
        } catch {
            print("[UITest] screenshot failed: \(error)")
            return nil
        }
    }

    /// The app's mean brightness, 0–1.
    ///
    /// Nothing else about a theme change is assertable: colours aren't exposed
    /// through the accessibility tree at all, so light-versus-dark has to become
    /// a number. Drawing the screenshot into a 1×1 context is what averages it.
    ///
    /// The app's *window* rather than the screen, because on macOS
    /// `XCUIScreen.main.screenshot()` — and `XCUIApplication.screenshot()` with
    /// it — captures the whole desktop, so the reading would say as much about
    /// the wallpaper and whatever else is open as about the theme.
    @MainActor
    static func meanBrightness(of app: XCUIApplication) -> Double? {
        #if os(macOS)
        let window = app.windows.firstMatch
        let screenshot = window.exists ? window.screenshot() : app.screenshot()
        #else
        let screenshot = app.screenshot()
        #endif
        #if canImport(UIKit)
        guard let cgImage = screenshot.image.cgImage else { return nil }
        #else
        guard let cgImage = screenshot.image
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #endif

        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        // Rec. 601 luma, which is close enough to perceived brightness for a
        // comparison between two runs of the same screen.
        let luma = 0.299 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[2])
        return luma / 255
    }

    /// The fraction of an element's pixels, 0–1, that stand out from its
    /// commonest shade: how much of it is actually drawn on.
    ///
    /// **What `meanBrightness` can't say.** A reader that paints nothing in
    /// dark mode is one flat `#171717`, which is as dark as a rendered one, so
    /// a brightness check passes it (#99). Text on a flat background is a few
    /// percent of pixels far from the background's shade; a blank page is
    /// none. The commonest shade stands in for the background, so this works
    /// the same in either theme without being told which.
    ///
    /// **The middle half only**, top to bottom. The reader runs under the
    /// glass toolbar and the floating bottom bar, whose buttons are drawn on
    /// whether the page is or not; a blank page with its bars intact would
    /// otherwise show a little ink and could pass.
    ///
    /// The screenshot is drawn into a grey buffer at a quarter of its size in
    /// each direction. Text survives that as clearly off-background pixels,
    /// and the buffer stays small enough to count in a moment.
    @MainActor
    static func inkFraction(of element: XCUIElement) -> Double? {
        #if canImport(UIKit)
        // Redrawn upright first: a landscape iPad screenshot is portrait pixels
        // plus an orientation flag, and the band below has to be the middle of
        // what is on screen, not a sideways strip of it.
        let shot = element.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = shot.scale
        let upright = UIGraphicsImageRenderer(size: shot.size, format: format).image { _ in
            shot.draw(in: CGRect(origin: .zero, size: shot.size))
        }
        guard let full = upright.cgImage else { return nil }
        #else
        guard let full = element.screenshot().image
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #endif
        let band = CGRect(x: 0, y: full.height / 4, width: full.width, height: full.height / 2)
        guard let cgImage = full.cropping(to: band) else { return nil }

        let width = max(1, cgImage.width / 4)
        let height = max(1, cgImage.height / 4)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var histogram = [Int](repeating: 0, count: 256)
        for value in pixels { histogram[Int(value)] += 1 }
        let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 0
        // 40 of 255 is well clear of anti-aliasing noise and gradients in the
        // chrome, and well inside the gap between either theme's text and its
        // background (#EDEDED on #171717, #0D0D0D on #FFFFFF).
        let ink = pixels.reduce(0) { $0 + (abs(Int($1) - background) > 40 ? 1 : 0) }
        return Double(ink) / Double(pixels.count)
    }

    /// Waits for the reader to draw its document, and returns the last
    /// `inkFraction` reading.
    ///
    /// **Why waiting on `reader.body` isn't enough.** That identifier is on
    /// the SwiftUI container, which exists the moment the reader opens. The
    /// web view inside it paints later, and on a loaded simulator much later:
    /// in the iPad store run that found this, the reader showed only its bars
    /// for about six seconds, then its text, and its photo after that. A shot
    /// taken on a fixed pause caught the blank stage, in either theme. That is
    /// the most likely explanation for #99.
    ///
    /// Done when the reading is past `threshold` and has stopped moving
    /// between two looks a second apart, so a photo still decoding gets its
    /// turn. Gives up after `timeout` and returns what it has, for the caller
    /// to assert on.
    @MainActor
    @discardableResult
    static func waitForReaderToDraw(
        in app: XCUIApplication,
        above threshold: Double,
        timeout: TimeInterval = 45
    ) -> Double {
        let body = element("reader.body", in: app)
        let deadline = Date().addingTimeInterval(timeout)
        var last = -1.0
        while Date() < deadline {
            let ink = inkFraction(of: body) ?? 0
            if ink > threshold, abs(ink - last) < 0.005 { return ink }
            last = ink
            Thread.sleep(forTimeInterval: 1)
        }
        return max(last, 0)
    }
}

extension XCUIElement {

    /// The one way this target presses a control: a mouse click on macOS and
    /// a tap everywhere else. Use it instead of `tap()`.
    ///
    /// Since macOS 27.0 (first seen 2026-09-24, still so on Xcode 27.2) a
    /// `tap()` on the Mac is a touch event, which the app's controls ignore, so
    /// the press is silently lost and the pointer never moves. Before that it
    /// behaved as a click (31 Mac UI tests green in August), which is why the
    /// target was written with `tap()` throughout. That was 20 of the 35
    /// Mac UI tests failing in #83, all of them with a control that "did not
    /// open". In the Xcode 27 SDK `tap()` is declared in
    /// `XCUIElementTouchEvents` and `click()` in `XCUIElementMouseEvents`.
    @MainActor
    func tapOrClick() {
        #if os(macOS)
        click()
        #else
        tap()
        #endif
    }
}
