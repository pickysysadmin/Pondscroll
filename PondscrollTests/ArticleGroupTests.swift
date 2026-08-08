//
//  ArticleGroupTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Article date grouping")
nonisolated struct ArticleGroupTests {

    /// Fixed calendar, timezone and locale. The header wording is asserted
    /// exactly, so none of the three may come from the machine running the test.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    /// 2023-11-14 22:13:20 UTC, a Tuesday.
    private static let now = TestDate.reference

    private func article(_ number: Int64, published: Date) -> ArticleSnapshot {
        ArticleSnapshot(
            id: Sample.itemID(number),
            feedID: "feed/2",
            title: "Title \(number)",
            author: nil,
            url: nil,
            publishedAt: published,
            crawledAt: published,
            contentHTML: "body",
            extractedHTML: nil,
            aiSummary: nil,
            isRead: false,
            readAt: nil,
            readingProgress: nil
        )
    }

    private func title(for date: Date, now: Date = ArticleGroupTests.now) -> String {
        ArticleGrouping.title(for: date, now: now, calendar: Self.calendar)
    }

    // MARK: - Headers

    @Test("The current day's header is TODAY")
    func todayHeader() {
        #expect(title(for: Self.now) == "TODAY")
        // Any instant that day, not just the one `now` sits on.
        #expect(title(for: Self.calendar.startOfDay(for: Self.now)) == "TODAY")
    }

    @Test("The previous day's header is YESTERDAY")
    func yesterdayHeader() {
        #expect(title(for: TestDate.daysAgo(1)) == "YESTERDAY")
    }

    @Test("Older days spell out the weekday, month, day and year, uppercased")
    func longHeader() {
        // 2023-11-11 — the Saturday before the reference Tuesday.
        #expect(title(for: TestDate.daysAgo(3)) == "SATURDAY, NOVEMBER 11, 2023")
    }

    /// The reason `now` is a parameter rather than `.now`: a list left open
    /// across midnight would otherwise keep calling yesterday "TODAY" forever.
    @Test("The same day becomes YESTERDAY once the clock crosses midnight")
    func headersFollowTheClockAcrossMidnight() {
        let day = Self.calendar.startOfDay(for: Self.now)
        let justBeforeMidnight = day.addingTimeInterval(86_399)
        let justAfterMidnight = day.addingTimeInterval(86_401)

        #expect(title(for: day, now: justBeforeMidnight) == "TODAY")
        #expect(title(for: day, now: justAfterMidnight) == "YESTERDAY")
    }

    // MARK: - Grouping

    @Test("Articles split into a group per publish day, in the order given")
    func groupsSplitOnTheDayBoundary() {
        let groups = ArticleGrouping.groups(
            for: [
                article(1, published: Self.now),
                article(2, published: Self.now.addingTimeInterval(-3_600)),
                article(3, published: TestDate.daysAgo(1)),
                article(4, published: TestDate.daysAgo(3)),
            ],
            now: Self.now,
            calendar: Self.calendar
        )

        #expect(groups.map(\.title) == ["TODAY", "YESTERDAY", "SATURDAY, NOVEMBER 11, 2023"])
        #expect(groups.map { $0.articles.count } == [2, 1, 1])
        #expect(groups[0].articles.map(\.id) == [Sample.itemID(1), Sample.itemID(2)])
    }

    /// A minute either side of midnight is two groups, not one — the boundary is
    /// the calendar day, not a 24-hour window from the newest article.
    @Test("A minute either side of midnight lands in different groups")
    func midnightSplitsTwoNearbyArticles() {
        let midnight = Self.calendar.startOfDay(for: Self.now)

        let groups = ArticleGrouping.groups(
            for: [
                article(1, published: midnight.addingTimeInterval(60)),
                article(2, published: midnight.addingTimeInterval(-60)),
            ],
            now: Self.now,
            calendar: Self.calendar
        )

        #expect(groups.count == 2)
        #expect(groups.map(\.title) == ["TODAY", "YESTERDAY"])
    }

    @Test("Oldest-first input produces headers in the same direction")
    func groupsFollowTheSortDirection() {
        let groups = ArticleGrouping.groups(
            for: [
                article(1, published: TestDate.daysAgo(3)),
                article(2, published: TestDate.daysAgo(1)),
                article(3, published: Self.now),
            ],
            now: Self.now,
            calendar: Self.calendar
        )

        #expect(groups.map(\.title) == ["SATURDAY, NOVEMBER 11, 2023", "YESTERDAY", "TODAY"])
    }

    @Test("No articles is no groups, not one empty one")
    func emptyInputProducesNoGroups() {
        #expect(ArticleGrouping.groups(for: [], now: Self.now, calendar: Self.calendar).isEmpty)
    }

    @Test("Group ids are distinct, so a ForEach can't collide on them")
    func groupIDsAreDistinct() {
        let groups = ArticleGrouping.groups(
            for: [
                article(1, published: Self.now),
                article(2, published: TestDate.daysAgo(1)),
                article(3, published: TestDate.daysAgo(3)),
            ],
            now: Self.now,
            calendar: Self.calendar
        )

        #expect(Set(groups.map(\.id)).count == groups.count)
    }
}
