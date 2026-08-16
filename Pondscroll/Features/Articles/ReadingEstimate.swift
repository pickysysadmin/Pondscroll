//
//  ReadingEstimate.swift
//  Pondscroll
//

import Foundation

/// How fast the reader reads, in words per minute.
///
/// A free number rather than the preset list this replaced. The presets existed
/// because a *stepper's* value can only be read back by parsing a label, which
/// this project has twice found to be an empty assertion on macOS — but a text
/// field does not have that problem. Its value is its text, so every rate in the
/// range is both typeable and assertable.
///
/// A namespace, not a type: the rate is an `Int` everywhere it is used, and
/// wrapping one integer in a struct would buy nothing but conversions. What is
/// shared is the range and the clamp, so those live here.
///
/// `nonisolated` because `ReadingEstimate` is, and the module defaults to
/// `@MainActor` isolation.
nonisolated enum ReadingSpeed {

    /// The number the WordPress plugin Eric already reads his own estimates
    /// from, so the app's numbers start where his expectations are.
    static let `default` = 250

    /// Zero would divide by zero in `ReadingEstimate.of`; the ceiling is the
    /// three digits the field accepts. Anyone reading past 999 wpm is not
    /// waiting on a "min read" estimate either way.
    static let range = 1...999

    /// Pulls any number into `range`.
    ///
    /// Every path that can introduce a rate goes through this: typed text, a
    /// value loaded from storage, and a value mirrored in from another device.
    /// That last one is why it cannot live in the view — a build with a
    /// different range can push its own number through iCloud, and clamping
    /// keeps that at the nearest end rather than resetting to the default.
    static func clamped(_ rate: Int) -> Int {
        min(max(rate, range.lowerBound), range.upperBound)
    }
}

/// How long the article is, and how long it will take to read.
///
/// A value rather than two computed properties on the view, so the rounding rule
/// is testable — a web view is not, and the byline this ends up in is baked into
/// the document.
///
/// The count is taken from `ArticlePlainText`, not from the HTML. Counting the
/// markup would count `<div`, `class="wp-block-group"` and every URL in every
/// `href` as words, and on a modern feed body the markup can outweigh the prose.
nonisolated struct ReadingEstimate: Equatable, Sendable {
    let words: Int
    /// Zero when there are no words. Never zero otherwise — see `of`.
    let minutes: Int

    /// Builds the estimate from a count that has already been taken.
    ///
    /// **Split from the scan because the two halves cost nothing alike.**
    /// Counting is linear in the document — hundreds of milliseconds for a body
    /// carrying inline base64 images — and is what `ArticleReaderModel` runs off
    /// the main actor. The arithmetic here is free, so a words-per-minute change
    /// re-derives from the stored count instead of re-reading the article.
    ///
    /// **Minutes round up, with a floor of one.** A 40-word link post is not a
    /// "0 min read", and truncation would call a 1,200-word article four minutes
    /// at 250 wpm when it is nearer five. Ceiling is also what the WordPress
    /// plugin the issue names does.
    init(words: Int, speed: Int) {
        guard words > 0 else {
            self.init(words: 0, minutes: 0)
            return
        }
        // Clamped again here rather than trusted. `AppSettings` cannot hold an
        // out-of-range rate, but this is an initialiser anyone can call, and a
        // zero reaching the division below would trap.
        let rate = ReadingSpeed.clamped(speed)
        let minutes = (words + rate - 1) / rate
        self.init(words: words, minutes: max(1, minutes))
    }

    /// The memberwise initialiser, kept private so every estimate goes through
    /// the rounding rule above rather than around it.
    private init(words: Int, minutes: Int) {
        self.words = words
        self.minutes = minutes
    }

    /// How many words a body holds.
    ///
    /// **The expensive half, and the reason it is callable on its own.** The
    /// reader scans once per document off the main actor and keeps the number;
    /// see `ArticleReaderModel.wordCount`.
    static func wordCount(of html: String) -> Int {
        ArticlePlainText.from(html)
            .split(whereSeparator: \.isWhitespace)
            .count
    }

    /// Scan and arithmetic together, for callers holding only the HTML.
    static func of(html: String, speed: Int) -> ReadingEstimate {
        ReadingEstimate(words: wordCount(of: html), speed: speed)
    }

    /// `1,234 words · 5 min read`, or nil when there is nothing to report.
    ///
    /// Nil rather than an empty string: the caller joins this into the byline,
    /// and a body with no words at all — a feed item that is a title and a link
    /// — must contribute no separator either.
    ///
    /// Grouped for the locale via `formatted()`, because a five-figure word
    /// count interpolated raw reads as a phone number.
    var displayText: String? {
        guard words > 0 else { return nil }
        let counted = words == 1 ? "1 word" : "\(words.formatted()) words"
        return "\(counted) · \(minutes) min read"
    }
}
