//
//  StoreScreenshotTests.swift
//  PondscrollUITests
//

import XCTest
#if canImport(UIKit)
import UIKit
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
            XCTAssertTrue(UITest.waitForSeededRows(in: app, timeout: 30))
            settle(3)
            shot("01-feeds-and-articles")
        } else {
            shot("01-feeds")
            category.tapOrClick()
            XCTAssertTrue(UITest.waitForSeededRows(in: app, timeout: 30))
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
        let ink = UITest.waitForReaderToDraw(in: app, above: Self.photoInk)
        XCTAssertGreaterThan(ink, Self.photoInk, "The reader never drew its article and photo")
        settle(2)
        shot("03-reader")

        XCTAssertTrue(UITest.openTypography("reader.typography", in: app, expecting: "reader.type.family"))
        settle(1)
        shot("04-typography")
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
        XCTAssertTrue(UITest.waitForSeededRows(in: app, timeout: 30))

        // The second NASA post, so the dark shot isn't the light one recoloured.
        let photoPosts = UITest.articleRows(in: app)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "NASA Image of the Day"))
        let post = photoPosts.element(boundBy: 1)
        XCTAssertTrue(post.waitForExistence(timeout: 10), "No second NASA Image of the Day row")
        post.tapOrClick()
        let body = UITest.element("reader.body", in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        let ink = UITest.waitForReaderToDraw(in: app, above: Self.photoInk)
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
    private func shot(_ name: String, window: XCUIElement? = nil) {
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
        let target = window ?? app?.windows.firstMatch
        let attachment = XCTAttachment(screenshot: target?.screenshot() ?? XCUIScreen.main.screenshot())
        #endif
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Images and favicons load on their own time, and nothing in the
    /// accessibility tree says when they're done. A screenshot is not an
    /// assertion, so a plain pause is the honest tool here.
    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
