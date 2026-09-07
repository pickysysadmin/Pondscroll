//
//  ArticleGroup.swift
//  Pondscroll
//

import Foundation

/// One date-headed run of rows in Pane 2.
///
/// Grouping is on `publishedAt`, never `crawledAt` — `crawledAt` is a sync and
/// retention timestamp, and rows ordered by it under headers grouped by publish
/// date would be filed under a header that contradicts them.
nonisolated struct ArticleGroup: Identifiable, Hashable, Sendable {

    /// Start of the group's day, in the calendar that built it.
    let day: Date
    /// `TODAY`, `YESTERDAY`, or `MONDAY, JULY 13, 2026`.
    let title: String
    let articles: [ArticleRow]

    /// Unique even if the same day were somehow to appear twice — article ids
    /// can't repeat, and a duplicate `id` in a `ForEach` is a rendering bug
    /// rather than an assertion failure.
    var id: String { "\(day.timeIntervalSinceReferenceDate)|\(articles.first?.id ?? "")" }
}

/// Turns a sorted article list into date groups.
///
/// Free functions rather than view code so the header wording and the day
/// boundaries are testable without rendering anything — the midnight rollover
/// in particular has no other way to be checked.
nonisolated enum ArticleGrouping {

    /// Splits `articles` where the publish day changes.
    ///
    /// Runs rather than a dictionary, so the order the store returned is the
    /// order that comes back out — both sort directions produce headers in the
    /// matching direction with no extra work.
    static func groups(
        for articles: [ArticleRow],
        now: Date,
        calendar: Calendar = .current
    ) -> [ArticleGroup] {
        var groups: [ArticleGroup] = []
        var currentDay: Date?
        var bucket: [ArticleRow] = []

        // One formatter for the whole list, not one per header.
        //
        // `longTitle` used to build its own, and `setLocalizedDateFormat
        // FromTemplate` is expensive enough that a few dozen date headers cost
        // ~130ms on the main actor — measured on an iPad Air with a 477-row
        // list, where it was the largest single cost of closing an article.
        // The formatter is built lazily so a list of only TODAY and YESTERDAY
        // headers still builds none at all.
        var formatter: DateFormatter?

        func flush() {
            guard let day = currentDay, !bucket.isEmpty else { return }
            groups.append(
                ArticleGroup(
                    day: day,
                    title: title(
                        for: day,
                        now: now,
                        calendar: calendar,
                        formatter: &formatter
                    ),
                    articles: bucket
                )
            )
            bucket.removeAll()
        }

        for article in articles {
            let day = calendar.startOfDay(for: article.publishedAt)
            if day != currentDay {
                flush()
                currentDay = day
            }
            bucket.append(article)
        }
        flush()

        return groups
    }

    /// The header text for a day.
    ///
    /// `now` is a parameter rather than `.now` so a list left open across
    /// midnight can be re-grouped by re-reading the clock, and so the boundary
    /// is testable.
    static func title(for day: Date, now: Date, calendar: Calendar = .current) -> String {
        var formatter: DateFormatter?
        return title(for: day, now: now, calendar: calendar, formatter: &formatter)
    }

    /// The same, reusing a formatter across a run of headers.
    ///
    /// `formatter` is `inout` and starts nil: the first long title builds one
    /// and every later title in the same list borrows it. See `groups(for:)`.
    private static func title(
        for day: Date,
        now: Date,
        calendar: Calendar,
        formatter: inout DateFormatter?
    ) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "TODAY" }

        let today = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return "YESTERDAY"
        }

        let reusable = formatter ?? longTitleFormatter(calendar: calendar)
        formatter = reusable
        return reusable.string(from: day).localizedUppercase
    }

    /// `MONDAY, JULY 13, 2026`.
    ///
    /// Built from a template rather than a literal format string so the field
    /// order follows the locale; only the uppercasing is Pondscroll's own.
    private static func longTitleFormatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? .current
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMMdyyyy")
        return formatter
    }
}
