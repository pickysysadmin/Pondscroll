//
//  StoreScreenshotTests.swift
//  PondscrollUITests
//

import XCTest
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Captures the App Store screenshots against the live App Review account.
///
/// **The one test in this target that touches the network**, which is why it
/// skips unless `scripts/store-screenshots.sh` launched it. That script passes
/// the reviewer account from `.env.local` as `TEST_RUNNER_` variables, which
/// xcodebuild hands to this runner with the prefix stripped. An ordinary suite
/// run sets none of them, so it skips in milliseconds and the target stays
/// offline, as `UITestSupport` promises.
///
/// It launches **without** `-PondscrollUITesting`: the real store, the real
/// sign-in sheet, and a real sync. The script erases the app first so every run
/// starts from the sign-in sheet.
///
/// Each shot is an `XCTAttachment` kept always. The script exports them from
/// the result bundle, named `NN-name.png` in the order taken.
nonisolated final class StoreScreenshotTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureStoreScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PONDSCROLL_SCREENSHOTS"] == "1",
              let server = env["PONDSCROLL_SCREENSHOT_URL"],
              let username = env["PONDSCROLL_SCREENSHOT_USER"],
              let password = env["PONDSCROLL_SCREENSHOT_PASSWORD"]
        else {
            throw XCTSkip("Store screenshots run only from scripts/store-screenshots.sh")
        }

        #if os(iOS)
        XCUIDevice.shared.appearance = .light
        if UITest.isPad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        #endif

        let app = XCUIApplication()
        #if os(macOS)
        // The real Mac app's saved window state comes along with its container.
        // If it was last quit with its window closed, it relaunches with none
        // and the run waits two minutes on a sync it can't see. Seen 2026-11-19.
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        #endif
        app.launch()
        self.app = app

        #if os(macOS)
        // And if a window still doesn't come up, ask for one.
        if !app.windows.firstMatch.waitForExistence(timeout: 10) {
            app.typeKey("n", modifierFlags: .command)
            XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10), "Pondscroll opened no window")
        }
        #endif

        signInIfAsked(app, server: server, username: username, password: password)

        // The sync is done when the feeds are in Pane 1 with their counts.
        let category = categoryRow("Space & Science", in: app)
        XCTAssertTrue(category.waitForExistence(timeout: 120), "The first sync never finished")
        settle(4) // favicons

        // Pane 1. The iPad and the Mac show the detail column beside it, so
        // the sidebar shot there is taken with a category already open instead.
        if !UITest.isCompact {
            category.tapOrClick()
            XCTAssertTrue(UITest.waitForSeededRows(in: app, timeout: 60))
            settle(3)
            shot("01-feeds-and-articles")
        } else {
            shot("01-feeds")
            category.tapOrClick()
            XCTAssertTrue(UITest.waitForSeededRows(in: app, timeout: 60))
            settle(3)
            shot("02-articles")
        }

        // Pane 3, on a NASA Image of the Day post — the one feed whose every
        // article opens on a full-width photo.
        let photoPost = UITest.articleRows(in: app)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "NASA Image of the Day"))
            .firstMatch
        XCTAssertTrue(photoPost.waitForExistence(timeout: 10), "No NASA Image of the Day row")
        photoPost.tapOrClick()
        XCTAssertTrue(UITest.element("reader.body", in: app).waitForExistence(timeout: 20))
        // The text and the photo, which a fixed pause doesn't reliably cover
        // on a busy simulator (#99), then a moment for the progress meter.
        let ink = UITest.waitForReaderToDraw(in: app, above: Self.photoInk, timeout: 90)
        XCTAssertGreaterThan(ink, Self.photoInk, "The reader never drew its article and photo")
        settle(2)
        shot("03-reader")

        XCTAssertTrue(UITest.openTypography("reader.typography", in: app, expecting: "reader.type.family"))
        settle(1)
        #if os(macOS)
        // The popover is its own window and hangs past the main window's
        // right edge, so a shot of the main window alone cuts it off.
        shot("04-typography", popover: app.popovers.firstMatch)
        #else
        shot("04-typography")
        #endif
        XCTAssertTrue(UITest.dismissPopover("reader.type.family", in: app))

        UITest.closeReader(in: app)
        XCTAssertTrue(UITest.element("articles.root", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(UITest.openSettings(in: app))
        settle(2)
        #if os(macOS)
        shot("05-settings", window: app.windows["Settings"])
        UITest.closeSettings(in: app)
        #else
        shot("05-settings")
        UITest.closeSettings(in: app)
        darkReaderShot(app, category: category)
        #endif
    }

    /// The reader again, with App Theme set to Dark.
    ///
    /// iPhone and iPad only: the Mac's shots follow the Mac's own appearance,
    /// and the committed ones are dark already. App Theme rather than
    /// `XCUIDevice.shared.appearance`, which doesn't reach the app on the
    /// cloned simulator xcodebuild runs this on.
    ///
    /// This shot was left out for a while because one simulator run drew the
    /// dark reader blank (#99). The later finding was that the reader can stay
    /// blank for several seconds after it opens on a busy simulator, in either
    /// theme, and the shot used to be taken on a fixed pause. It now waits for
    /// the article and photo to be drawn, and fails rather than capture a
    /// blank page.
    @MainActor
    private func darkReaderShot(_ app: XCUIApplication, category: XCUIElement) {
        XCTAssertTrue(UITest.chooseTheme("Dark", in: app), "Could not choose the Dark theme")
        // A phone comes back from Settings on Pane 1; an iPad still has the
        // folder open beside it, and tapping it again is harmless.
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        category.tapOrClick()
        XCTAssertTrue(UITest.waitForSeededRows(in: app, timeout: 60))

        // The second NASA post, so the dark shot isn't the light one recoloured.
        let photoPosts = UITest.articleRows(in: app)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "NASA Image of the Day"))
        let post = photoPosts.element(boundBy: 1)
        XCTAssertTrue(post.waitForExistence(timeout: 10), "No second NASA Image of the Day row")
        post.tapOrClick()
        let body = UITest.element("reader.body", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        let ink = UITest.waitForReaderToDraw(in: app, above: Self.photoInk, timeout: 90)
        XCTAssertGreaterThan(ink, Self.photoInk, "The dark reader never drew its article and photo")
        settle(2)
        shot("06-reader-dark")
    }

    /// How much of the reader's middle has to be drawn on before a NASA post
    /// counts as loaded. Its text alone is a line or two, well under this;
    /// the photo fills most of the band, well over it. So passing this means
    /// the photo is in, not just the words.
    private static let photoInk = 0.03

    // MARK: - Steps

    @MainActor
    private func signInIfAsked(
        _ app: XCUIApplication,
        server: String,
        username: String,
        password: String
    ) {
        let address = UITest.element("account.address", in: app)
        guard address.waitForExistence(timeout: 15) else { return } // already signed in

        // The sheet's address field wants a host, not a URL.
        let host = server
            .replacingOccurrences(of: "https://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        fill(address, with: host)
        fill(UITest.element("account.username", in: app), with: username)
        fill(UITest.element("account.password", in: app), with: password)

        let submit = UITest.element("account.submit", in: app)
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        submit.tapOrClick()
        XCTAssertTrue(
            // Long, for the Mac: its test build is signed ad hoc, so a
            // firewall like Little Snitch asks about it afresh and someone has
            // to answer before the sign-in can go through.
            UITest.element("account.root", in: app).waitForNonExistence(timeout: 180),
            "Sign-in did not complete: \(UITest.element("account.error", in: app).label)"
        )
    }

    @MainActor
    private func fill(_ field: XCUIElement, with text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tapOrClick()
        field.typeText(text)
    }

    @MainActor
    private func categoryRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        UITest.elements(startingWith: "sidebar.category.", in: app)
            .matching(NSPredicate(format: "label BEGINSWITH %@", name))
            .firstMatch
    }

    /// The PNG is redrawn upright first. A landscape iPad screenshot comes
    /// back as portrait pixels plus an orientation flag, and App Store Connect
    /// checks pixel dimensions, so 2064x2752 with a rotate flag isn't a valid
    /// landscape 13-inch shot. Redrawing applies the rotation to the pixels.
    /// The app under test, for the Mac's window screenshots.
    @MainActor private var app: XCUIApplication?

    @MainActor
    private func shot(_ name: String, window: XCUIElement? = nil, popover: XCUIElement? = nil) {
        #if canImport(UIKit)
        let image = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let upright = UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        let attachment = XCTAttachment(data: upright, uniformTypeIdentifier: "public.png")
        #else
        // The window, not the screen: a macOS screen shot is the whole desktop.
        // The script pads it out to a 16:10 App Store size.
        guard let target = window ?? app?.windows.firstMatch,
              let png = Self.windowShot(target, popover: popover)
        else {
            XCTFail("Couldn't take the \(name) shot")
            return
        }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        #endif
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    #if os(macOS)
    /// macOS 27's corner radii, in points: a window with a toolbar, and a
    /// popover. Measured from the shots, not documented anywhere. Slightly
    /// generous is the safe side: it trims a hair of the window's own edge
    /// rather than leaving whatever is behind the corner showing.
    private static let windowCornerRadius: CGFloat = 24
    private static let popoverCornerRadius: CGFloat = 16
    /// A popover's frame is its window, which leaves room round the bubble
    /// for the drop shadow (and the arrow, which sits over the main window).
    /// Measured, like the radii.
    private static let popoverShadowInset: CGFloat = 14

    /// The colour `scripts/store-screenshots.sh` pads the Mac shots with
    /// (E9EEF3), so what's painted here and what's padded there are one field.
    private static let padColor = CGColor(srgbRed: 0xE9 / 255, green: 0xEE / 255, blue: 0xF3 / 255, alpha: 1)

    /// A window, plus an open popover if given, cut out of a full-screen shot.
    ///
    /// Not `XCUIElement.screenshot()`: that copies a rectangle, so the
    /// window's rounded corners came with whatever was behind them (another
    /// window's text, the desktop), and a popover hanging past the window's
    /// edge was cut off at it. This crops the screen to the window and popover
    /// together and paints everything outside their rounded outlines with the
    /// padding colour.
    @MainActor
    private static func windowShot(_ window: XCUIElement, popover: XCUIElement?) -> Data? {
        let screen = XCUIScreen.main.screenshot().image
        guard let source = screen.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        // Pixels per point. Not from `screen.size`: XCTest's image reports its
        // size in pixels, so that ratio is always 1. `XCUIScreen.main` is the
        // menu-bar display, which is `NSScreen.screens[0]`.
        guard let display = NSScreen.screens.first else { return nil }
        let scale = CGFloat(source.width) / display.frame.width

        var parts = [(frame: window.frame, radius: windowCornerRadius)]
        if let popover, popover.exists {
            parts.append((popover.frame.insetBy(dx: popoverShadowInset, dy: popoverShadowInset), popoverCornerRadius))
        }
        let bounds = parts.map(\.frame).reduce(parts[0].frame) { $0.union($1) }.integral
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)

        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        context.setFillColor(padColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Element frames are in points from the screen's top left; the context
        // is in pixels from its bottom left.
        func pixels(_ rect: CGRect) -> CGRect {
            CGRect(
                x: (rect.minX - bounds.minX) * scale,
                y: CGFloat(height) - (rect.maxY - bounds.minY) * scale,
                width: rect.width * scale,
                height: rect.height * scale
            )
        }
        let outline = CGMutablePath()
        for part in parts {
            let radius = part.radius * scale
            outline.addRoundedRect(in: pixels(part.frame), cornerWidth: radius, cornerHeight: radius)
        }
        context.addPath(outline)
        context.clip()
        context.draw(source, in: CGRect(
            x: -bounds.minX * scale,
            y: CGFloat(height) + bounds.minY * scale - CGFloat(source.height),
            width: CGFloat(source.width),
            height: CGFloat(source.height)
        ))

        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    #endif

    /// Images and favicons load on their own time, and nothing in the
    /// accessibility tree says when they're done. A screenshot is not an
    /// assertion, so a plain pause is the honest tool here.
    ///
    /// On a slow connection `EXTRA_WAIT=<seconds>` (passed through by the
    /// script) is added to every pause.
    private func settle(_ seconds: TimeInterval) {
        let extra = ProcessInfo.processInfo.environment["PONDSCROLL_SCREENSHOT_EXTRA_WAIT"]
            .flatMap(TimeInterval.init) ?? 0
        Thread.sleep(forTimeInterval: seconds + extra)
    }
}
