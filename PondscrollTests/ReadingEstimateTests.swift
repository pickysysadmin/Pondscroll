//
//  ReadingEstimateTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The reader's word count and read-time estimate.
///
/// The measuring is what's under test rather than the line it ends up in: the
/// byline is baked into a `WKWebView`'s document, which is the half a unit test
/// can't see.
@Suite("Reading estimate")
struct ReadingEstimateTests {

    // MARK: - Counting

    @Test("Markup is not counted as words")
    func markupIsNotCounted() {
        // The reason this goes through `ArticlePlainText` at all. Counted raw,
        // the tags and the URL outnumber the prose four to one.
        let html = """
        <div class="wp-block-group"><p>One <a href="https://example.com/a/b">two</a> three.</p></div>
        """
        #expect(ReadingEstimate.of(html: html, speed: 250).words == 3)
    }

    @Test("Entities and block boundaries resolve before the count")
    func entitiesAndBoundariesResolve() {
        // `</p><p>` welds two sentences into one word without the block-boundary
        // break, and `&amp;` would count as a word of its own undecoded.
        let html = "<p>Salt &amp; pepper</p><p>Bread</p>"
        #expect(ReadingEstimate.of(html: html, speed: 250).words == 4)
    }

    // MARK: - Minutes

    @Test("Minutes round up, and a short post is never a zero-minute read")
    func minutesRoundUp() {
        let short = ReadingEstimate.of(html: words(40), speed: 250)
        #expect(short.minutes == 1)

        // 1,200 at 250 is 4.8 — nearer five minutes than the four truncation
        // gives.
        let long = ReadingEstimate.of(html: words(1_200), speed: 250)
        #expect(long.minutes == 5)

        // An exact multiple doesn't gain a spurious minute.
        let exact = ReadingEstimate.of(html: words(500), speed: 250)
        #expect(exact.minutes == 2)
    }

    @Test("A faster rate is a shorter estimate of the same article")
    func speedChangesTheEstimate() {
        let html = words(1_000)
        #expect(ReadingEstimate.of(html: html, speed: 100).minutes == 10)
        #expect(ReadingEstimate.of(html: html, speed: 250).minutes == 4)
        #expect(ReadingEstimate.of(html: html, speed: 500).minutes == 2)
    }

    // MARK: - Display

    @Test("An empty body contributes nothing to the byline")
    func emptyBodyHasNoDisplayText() {
        // A feed item that is a title and a link. The byline joins on this being
        // nil, so an empty string here would leave a dangling separator.
        let estimate = ReadingEstimate.of(html: "<p></p>", speed: 250)
        #expect(estimate.words == 0)
        #expect(estimate.minutes == 0)
        #expect(estimate.displayText == nil)
    }

    @Test("The count is grouped, and one word is not one words")
    func displayTextReads() {
        let estimate = ReadingEstimate.of(html: words(1_234), speed: 250)
        // Grouped for the locale — asserted through the same formatter rather
        // than against a literal, since the separator is not a comma everywhere.
        #expect(estimate.displayText == "\(1_234.formatted()) words · 5 min read")

        #expect(ReadingEstimate.of(html: "<p>Word</p>", speed: 250).displayText
            == "1 word · 1 min read")
    }

    // MARK: - Speed

    @Test("A rate inside the range is left alone")
    func clampPassesValidRatesThrough() {
        #expect(ReadingSpeed.clamped(260) == 260)
        #expect(ReadingSpeed.clamped(1) == 1)
        #expect(ReadingSpeed.clamped(999) == 999)
        #expect(ReadingSpeed.clamped(ReadingSpeed.default) == 250)
    }

    @Test("A rate outside the range is pulled to the nearest end")
    func clampPullsOutOfRangeRatesIn() {
        // The key is mirrored through iCloud, so another device's build can send
        // anything at all.
        #expect(ReadingSpeed.clamped(9_000) == 999)
        #expect(ReadingSpeed.clamped(1_000) == 999)
        #expect(ReadingSpeed.clamped(0) == 1)
        #expect(ReadingSpeed.clamped(-20) == 1)
    }

    @Test("A zero rate divides by nothing, so the estimate clamps it too")
    func zeroSpeedDoesNotTrap() {
        // `AppSettings` cannot hold a zero, but `of` is a static anyone can call
        // and the division below it would trap on one.
        #expect(ReadingEstimate.of(html: words(100), speed: 0).minutes == 100)
        #expect(ReadingEstimate.of(html: words(100), speed: -5).minutes == 100)
    }

    // MARK: - Counting apart from rounding

    /// The reader scans once, off the main actor, and keeps the number — so the
    /// two halves have to agree with the one-shot `of` for every rate, or a
    /// words-per-minute change would show a different estimate than opening the
    /// same article again does.
    @Test("A stored count re-derives exactly what a fresh scan would")
    func countAndRateComposeIntoTheSameEstimate() {
        let html = words(1_000)
        let count = ReadingEstimate.wordCount(of: html)

        #expect(count == 1_000)
        for speed in [1, 100, 250, 999, 0, -5] {
            #expect(ReadingEstimate(words: count, speed: speed)
                == ReadingEstimate.of(html: html, speed: speed))
        }
    }

    @Test("A zero count is zero minutes at any rate")
    func zeroCountIsNotAOneMinuteRead() {
        // The floor of one minute applies to articles, not to a feed item that
        // is a title and a link — that one has to contribute no byline at all.
        let estimate = ReadingEstimate(words: 0, speed: 250)
        #expect(estimate.minutes == 0)
        #expect(estimate.displayText == nil)
    }

    // MARK: - Support

    private func words(_ count: Int) -> String {
        "<p>" + Array(repeating: "word", count: count).joined(separator: " ") + "</p>"
    }
}
