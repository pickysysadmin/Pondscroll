//
//  PerformanceTests.swift
//  PondscrollUITests
//

import XCTest

/// The performance pass, against a realistic cache: 120 articles across five
/// feeds and ten days.
///
/// **What these numbers are and aren't.** XCUITest drives the app across a
/// process boundary, and a synthesized swipe costs far more in the harness than
/// the app spends drawing. So these are not frame-rate measurements — they are
/// regression tripwires with deliberately generous ceilings. What they would
/// actually catch is the class of mistake that makes a list stop being cheap:
/// a `List` that stopped being lazy, a reload triggered per row, a scope switch
/// that re-fetches the whole cache several times over. Timings are printed
/// every run so a drift is visible before a ceiling is hit.
///
/// Observed when this suite was written, for reading the printed numbers
/// against — per operation, Mac / iPhone 17 Pro / iPad Pro 11-inch (M5):
///
/// - a swipe through the list: 0.70 / 2.67 / 2.71 s
/// - a scope switch: 3.15 / 5.27 / 3.43 s
/// - a reader round trip: 6.21 / 6.67 / 6.56 s
///
/// The ceilings sit at roughly double the slowest of those. A synthesized
/// gesture and the accessibility snapshot behind each query are most of what is
/// being timed, which is why they can't be tight.
nonisolated final class PerformanceTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    /// Scrolling the whole list, top to bottom and back.
    @MainActor
    func testScrollingTheFullListStaysResponsive() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        // The list itself, not the application element: `swipeUp()` on an
        // AppKit application has no hit point and fails outright.
        let list = UITest.element("articles.root", in: app)
        let swipes = 12
        let down = time { for _ in 0..<swipes { UITest.scroll(list, towardsEnd: true) } }
        // A `List` is lazy, so rows below the fold don't exist until they are
        // scrolled to. Reaching new ones is the proof the scroll went anywhere.
        let deepRowCount = UITest.articleRows(in: app).count
        XCTAssertGreaterThan(deepRowCount, 0, "Scrolling emptied the list")

        let up = time { for _ in 0..<swipes { UITest.scroll(list, towardsEnd: false) } }

        report("scroll down", seconds: down, over: swipes)
        report("scroll up", seconds: up, over: swipes)
        XCTAssertLessThan(
            down / Double(swipes),
            5.0,
            "Scrolling down cost \(seconds(down / Double(swipes))) a swipe"
        )
        XCTAssertLessThan(
            up / Double(swipes),
            5.0,
            "Scrolling up cost \(seconds(up / Double(swipes))) a swipe"
        )
    }

    /// Switching scope in Pane 1 — the whole query re-runs each time.
    @MainActor
    func testSwitchingScopesStaysResponsive() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        if UITest.isCompact {
            app.navigationBars.buttons.element(boundBy: 0).tapOrClick()
            XCTAssertTrue(
                UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10),
                "Could not get back to Pane 1"
            )
        }

        let scopes = ["sidebar.feed.feed/1", "sidebar.feed.feed/3", "sidebar.row.all"]
        var switches = 0
        let elapsed = time {
            for _ in 0..<3 {
                for identifier in scopes {
                    if UITest.isCompact, !UITest.element("sidebar.root", in: app).exists {
                        app.navigationBars.buttons.element(boundBy: 0).tapOrClick()
                        _ = UITest.element("sidebar.root", in: app).waitForExistence(timeout: 10)
                    }
                    let row = UITest.element(identifier, in: app)
                    guard row.waitForExistence(timeout: 10) else { continue }
                    row.tapOrClick()
                    _ = UITest.element("articles.root", in: app).waitForExistence(timeout: 10)
                    switches += 1
                }
            }
        }

        XCTAssertEqual(switches, 9, "Some scope switches never happened")
        report("scope switch", seconds: elapsed, over: switches)
        // Generous, and it has to be: most of a switch's measured cost is the
        // accessibility snapshot the query takes of a tree with 120 rows in it,
        // not the fetch. What this catches is an order-of-magnitude change.
        XCTAssertLessThan(
            elapsed / Double(switches),
            10.0,
            "A scope switch cost \(seconds(elapsed / Double(switches)))"
        )
    }

    /// Opening the reader and closing it again, repeatedly.
    ///
    /// Each open loads the article, marks it read through the queue, reloads
    /// Pane 2 and Pane 1's counts, and builds a document for the web view — the
    /// heaviest single interaction in the app.
    @MainActor
    func testOpeningAndClosingTheReaderStaysResponsive() {
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.openArticleList(in: app), "Pane 2 did not appear")
        XCTAssertTrue(UITest.waitForSeededRows(in: app), "The fixture seeded no rows")

        let rounds = 4
        var opened = 0
        let elapsed = time {
            for _ in 0..<rounds {
                let row = UITest.articleRows(in: app).element(boundBy: 0)
                guard row.waitForExistence(timeout: 10) else { continue }
                row.tapOrClick()
                guard UITest.element("reader.body", in: app).waitForExistence(timeout: 15) else {
                    continue
                }
                let close = app.buttons["reader.close"].firstMatch
                guard close.waitForExistence(timeout: 10) else { continue }
                close.tapOrClick()
                _ = UITest.element("articles.root", in: app).waitForExistence(timeout: 10)
                opened += 1
            }
        }

        XCTAssertEqual(opened, rounds, "Some reader round trips never completed")
        report("reader open and close", seconds: elapsed, over: opened)
        XCTAssertLessThan(
            elapsed / Double(opened),
            15.0,
            "A reader round trip cost \(seconds(elapsed / Double(opened)))"
        )
    }

    // MARK: - Helpers

    @MainActor
    private func time(_ work: () -> Void) -> TimeInterval {
        let start = Date()
        work()
        return Date().timeIntervalSince(start)
    }

    private func seconds(_ value: TimeInterval) -> String {
        String(format: "%.2f s", value)
    }

    private func report(_ what: String, seconds elapsed: TimeInterval, over count: Int) {
        print(
            "[UITest] \(what): \(seconds(elapsed)) over \(count) "
            + "(\(seconds(elapsed / Double(count))) each)"
        )
    }
}
