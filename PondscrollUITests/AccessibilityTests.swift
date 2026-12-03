//
//  AccessibilityTests.swift
//  PondscrollUITests
//

import XCTest

/// VoiceOver labels on every bar control, across all three bars.
///
/// Pondscroll has three: Pane 1's toolbar, Pane 2's floating bar and Pane 3's.
/// Every control in them is an unlabelled SF Symbol, so without an explicit
/// `.accessibilityLabel` VoiceOver reads the symbol's own name — "circle",
/// "line.3.horizontal" — or nothing at all.
///
/// The labels are asserted on rather than the identifiers, because an
/// identifier is for tests and a label is the feature. AppKit's empty-label
/// behaviour covers a `Text` in a `List` row, a `Text` in a sheet and the
/// rendered web document; a `Button`'s own label it reports, which is what
/// makes this suite portable.
nonisolated final class AccessibilityTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    /// Pane 2's bar: mark-all-as-read, the two filter buttons, search, and the
    /// pane's own text options.
    @MainActor
    func testArticleListBarIsLabelled() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        assertLabel("articles.bar.markAllRead", is: "Mark all as read", in: app)
        assertLabel("articles.bar.unread", is: "Show unread only", in: app)
        assertLabel("articles.bar.all", is: "Show all articles", in: app)
        assertLabel("articles.bar.search", is: "Search", in: app)
        assertLabel("articles.bar.typography", is: "Text options", in: app)
    }

    /// Pane 3's bar, in whichever of its two shapes this machine has.
    ///
    /// Five controls where Apple Intelligence is available and four where it
    /// isn't. A committed test that assumed either number would pass here and
    /// fail on a fresh checkout, so the summarize button is asserted only when
    /// it exists — and its absence is checked to be *total* rather than a
    /// present-but-broken control.
    @MainActor
    func testReaderBarIsLabelledInBothOfItsShapes() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        UITest.articleRows(in: app).element(boundBy: 0).tapOrClick()
        XCTAssertTrue(
            UITest.element("reader.body", in: app).waitForExistence(timeout: 10),
            "The reader did not open"
        )

        // The article is unread until `open` marks it, so either label is
        // correct depending on how fast the write landed.
        assertLabel("reader.bar.read", isOneOf: ["Mark as read", "Mark as unread"], in: app)
        assertLabel("reader.bar.fullText", isOneOf: ["Full text", "Show original"], in: app)
        assertLabel("reader.bar.share", is: "Share article", in: app)

        let summarize = UITest.element("reader.bar.summarize", in: app)
        if summarize.exists {
            assertLabel(
                "reader.bar.summarize",
                isOneOf: [
                    "Summarize article",
                    "Show summary",
                    "Too long to summarize on this device"
                ],
                in: app
            )
            print("[UITest] reader bar: five controls (Apple Intelligence available)")
        } else {
            print("[UITest] reader bar: four controls (Apple Intelligence unavailable)")
            // The plan asks for the control to be absent rather than dead, so
            // the explanation line that belongs to it must be absent too.
            XCTAssertFalse(
                UITest.element("reader.summarize.unavailable", in: app).exists,
                "The summarize explanation is on screen without a summarize button"
            )
        }
    }

    /// Pane 1's toolbar. macOS draws no gear — `Settings` is a scene on ⌘,
    /// there — so only the refresh button is common to all three.
    @MainActor
    func testSidebarToolbarIsLabelled() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(
            UITest.element("sidebar.root", in: app).waitForExistence(timeout: 20),
            "Pane 1 did not appear"
        )

        // `.firstMatch`: a toolbar button's identifier matches both the button
        // and its image, and the plain subscript throws on two matches.
        let refresh = app.buttons["sidebar.refresh"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 10), "The refresh button is missing")
        XCTAssertFalse(refresh.label.isEmpty, "The refresh button has no VoiceOver label")

        #if !os(macOS)
        let settings = app.buttons["sidebar.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "The settings button is missing")
        XCTAssertFalse(settings.label.isEmpty, "The settings button has no VoiceOver label")
        #endif

        #if os(iOS)
        let unreadOnly = app.buttons["sidebar.unreadOnly"].firstMatch
        XCTAssertTrue(unreadOnly.waitForExistence(timeout: 10), "The filter toggle is missing")
        XCTAssertEqual(unreadOnly.label, "Show unread only")
        #endif
    }

    /// Rows speak as one line rather than four fragments.
    ///
    /// iOS only. AppKit reports an empty accessibility label for a `List` row's
    /// content even where SwiftUI sets one explicitly, which is a platform
    /// reporting quirk rather than a missing label — the same finding Chunk 4
    /// recorded and Chunk 9 extended to a `Text` in a sheet.
    @MainActor
    func testArticleRowsSpeakAsOneLine() throws {
        #if os(iOS)
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let row = UITest.articleRows(in: app).element(boundBy: 0)
        let label = row.label
        XCTAssertFalse(label.isEmpty, "An article row has no VoiceOver label")
        // Source, time, headline, read state — one utterance, not four.
        XCTAssertTrue(
            label.contains("unread") || label.contains("read"),
            "A row's label doesn't say whether it has been read: \(label)"
        )
        XCTAssertGreaterThan(
            label.split(separator: ",").count,
            2,
            "A row's label is a fragment rather than a line: \(label)"
        )
        #else
        throw XCTSkip("AppKit reports empty labels for a List row's content")
        #endif
    }

    // MARK: - Helpers

    @MainActor
    private func assertLabel(_ identifier: String, is expected: String, in app: XCUIApplication) {
        assertLabel(identifier, isOneOf: [expected], in: app)
    }

    @MainActor
    private func assertLabel(
        _ identifier: String,
        isOneOf expected: [String],
        in app: XCUIApplication
    ) {
        let element = UITest.element(identifier, in: app)
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(identifier) is missing")
        guard element.exists else { return }
        XCTAssertTrue(
            expected.contains(element.label),
            "\(identifier) reads \"\(element.label)\", expected one of \(expected)"
        )
    }
}
