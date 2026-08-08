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
        #expect(ReadingEstimate.of(html: html, speed: .average).words == 3)
    }

    @Test("Entities and block boundaries resolve before the count")
    func entitiesAndBoundariesResolve() {
        // `</p><p>` welds two sentences into one word without the block-boundary
        // break, and `&amp;` would count as a word of its own undecoded.
        let html = "<p>Salt &amp; pepper</p><p>Bread</p>"
        #expect(ReadingEstimate.of(html: html, speed: .average).words == 4)
    }

    // MARK: - Minutes

    @Test("Minutes round up, and a short post is never a zero-minute read")
    func minutesRoundUp() {
        let short = ReadingEstimate.of(html: words(40), speed: .average)
        #expect(short.minutes == 1)

        // 1,200 at 250 is 4.8 — nearer five minutes than the four truncation
        // gives.
        let long = ReadingEstimate.of(html: words(1_200), speed: .average)
        #expect(long.minutes == 5)

        // An exact multiple doesn't gain a spurious minute.
        let exact = ReadingEstimate.of(html: words(500), speed: .average)
        #expect(exact.minutes == 2)
    }

    @Test("A faster rate is a shorter estimate of the same article")
    func speedChangesTheEstimate() {
        let html = words(1_000)
        #expect(ReadingEstimate.of(html: html, speed: .slow).minutes == 10)
        #expect(ReadingEstimate.of(html: html, speed: .average).minutes == 4)
        #expect(ReadingEstimate.of(html: html, speed: .rapid).minutes == 2)
    }

    // MARK: - Display

    @Test("An empty body contributes nothing to the byline")
    func emptyBodyHasNoDisplayText() {
        // A feed item that is a title and a link. The byline joins on this being
        // nil, so an empty string here would leave a dangling separator.
        let estimate = ReadingEstimate.of(html: "<p></p>", speed: .average)
        #expect(estimate.words == 0)
        #expect(estimate.minutes == 0)
        #expect(estimate.displayText == nil)
    }

    @Test("The count is grouped, and one word is not one words")
    func displayTextReads() {
        let estimate = ReadingEstimate.of(html: words(1_234), speed: .average)
        // Grouped for the locale — asserted through the same formatter rather
        // than against a literal, since the separator is not a comma everywhere.
        #expect(estimate.displayText == "\(1_234.formatted()) words · 5 min read")

        #expect(ReadingEstimate.of(html: "<p>Word</p>", speed: .average).displayText
            == "1 word · 1 min read")
    }

    // MARK: - Speed

    @Test("A stored rate no case names is read as the nearest one")
    func nearestSnapsToACase() {
        // The key is mirrored through iCloud, so another device's build can send
        // anything at all.
        #expect(ReadingSpeed.nearest(toWordsPerMinute: 260) == .average)
        #expect(ReadingSpeed.nearest(toWordsPerMinute: 9_000) == .rapid)
        #expect(ReadingSpeed.nearest(toWordsPerMinute: -20) == .slow)
        // A tie goes to the faster rate.
        #expect(ReadingSpeed.nearest(toWordsPerMinute: 275) == .brisk)
    }

    // MARK: - Support

    private func words(_ count: Int) -> String {
        "<p>" + Array(repeating: "word", count: count).joined(separator: " ") + "</p>"
    }
}
