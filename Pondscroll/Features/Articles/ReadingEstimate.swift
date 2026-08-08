//
//  ReadingEstimate.swift
//  Pondscroll
//

import Foundation

/// How fast the reader reads, in words per minute.
///
/// **The raw value is the rate**, the way `RetentionPolicy`'s is its day count —
/// so the arithmetic reads as itself and the stored `Double` is the number the
/// picker names.
///
/// Presets rather than a free number, for the reason the retention picker gives:
/// every value is reachable by a tap that names it. A stepper's value can only
/// be read back by parsing a label, which is the assertion this project has
/// twice found to be empty on macOS.
///
/// `nonisolated` because `ReadingEstimate` is, and the module defaults to
/// `@MainActor` isolation.
nonisolated enum ReadingSpeed: Int, CaseIterable, Identifiable, Sendable {
    case slow = 100
    case relaxed = 150
    case steady = 200
    case average = 250
    case brisk = 300
    case quick = 350
    case fast = 400
    case veryFast = 450
    case rapid = 500

    var id: Int { rawValue }

    /// The number the WordPress plugin Eric already reads his own estimates
    /// from, so the app's numbers start where his expectations are.
    static let `default` = ReadingSpeed.average

    var displayName: String { "\(rawValue) wpm" }

    /// Maps any stored number onto a case.
    ///
    /// Nothing has written this key yet, so there is no legacy value to migrate
    /// — but the key is mirrored through iCloud, which means another device's
    /// build can send a rate no case here names. Snapping to the nearest keeps
    /// someone's 275 at 300 instead of silently resetting them to the default.
    static func nearest(toWordsPerMinute rate: Int) -> ReadingSpeed {
        if let exact = ReadingSpeed(rawValue: rate) { return exact }
        // Ties go to the faster rate, which is the smaller estimate. Neither
        // direction is wrong at a 50-wpm tie; this is a coin toss spelled out
        // so it can't vary by platform.
        return allCases.min { lhs, rhs in
            let left = abs(lhs.rawValue - rate)
            let right = abs(rhs.rawValue - rate)
            return left == right ? lhs.rawValue > rhs.rawValue : left < right
        } ?? .default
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

    /// Builds the estimate for one article body.
    ///
    /// **Minutes round up, with a floor of one.** A 40-word link post is not a
    /// "0 min read", and truncation would call a 1,200-word article four minutes
    /// at 250 wpm when it is nearer five. Ceiling is also what the WordPress
    /// plugin the issue names does.
    static func of(html: String, speed: ReadingSpeed) -> ReadingEstimate {
        let words = ArticlePlainText.from(html)
            .split(whereSeparator: \.isWhitespace)
            .count
        guard words > 0 else { return ReadingEstimate(words: 0, minutes: 0) }

        let minutes = (words + speed.rawValue - 1) / speed.rawValue
        return ReadingEstimate(words: words, minutes: max(1, minutes))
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
