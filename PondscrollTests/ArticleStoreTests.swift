//
//  ArticleStoreTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Article store — ingest and read state")
struct ArticleStoreTests {

    // MARK: Upsert

    @Test("Upserting the same article twice leaves one row")
    func upsertIsIdempotent() async throws {
        let store = try makeTestStore()
        let item = Sample.item(id: Sample.itemID(1))

        try await store.upsert([item])
        try await store.upsert([item])

        let articles = try await store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(articles.count == 1)
    }

    @Test("A payload repeating an id inserts it once")
    func duplicateIDsWithinOnePayload() async throws {
        let store = try makeTestStore()
        let id = Sample.itemID(1)

        try await store.upsert([
            Sample.item(id: id, title: "First"),
            Sample.item(id: id, title: "Second"),
        ])

        let articles = try await store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(articles.count == 1)
        #expect(articles.first?.title == "Second")
    }

    @Test("Re-upserting does not clobber local read state")
    func upsertPreservesLocalReadState() async throws {
        // This is the whole reason upsert doesn't touch read state. The server
        // payload here still says unread, because it was fetched before the tap
        // was pushed. Taking its word for it silently reverts the user.
        let store = try makeTestStore()
        let id = Sample.itemID(1)

        try await store.upsert([Sample.item(id: id, isRead: false)])
        try await store.setRead(id, true)
        try await store.upsert([Sample.item(id: id, title: "Updated", isRead: false)])

        let article = try #require(try await store.article(id: id))
        #expect(article.isRead)
        // The content half of the refresh still landed.
        #expect(article.title == "Updated")
    }

    @Test("A newly inserted article takes its read state from the payload")
    func insertTakesServerReadState() async throws {
        let store = try makeTestStore()

        try await store.upsert([
            Sample.item(id: Sample.itemID(1), isRead: true),
            Sample.item(id: Sample.itemID(2), isRead: false),
        ])

        let read = try #require(try await store.article(id: Sample.itemID(1)))
        let unread = try #require(try await store.article(id: Sample.itemID(2)))
        #expect(read.isRead)
        #expect(read.readAt != nil)
        #expect(!unread.isRead)
        #expect(unread.readAt == nil)
    }

    @Test("Decimal ids are normalized to the long form on the way in")
    func decimalIDsAreNormalized() async throws {
        // `stream/items/ids` returns decimal and `stream/items/contents` long.
        // Storing either verbatim makes every article look new on every sync.
        let store = try makeTestStore()

        try await store.upsert([Sample.item(id: Sample.decimalItemID(42))])

        let articles = try await store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(articles.first?.id == Sample.itemID(42))
        // Both forms find the same row.
        #expect(try await store.article(id: Sample.decimalItemID(42)) != nil)
        #expect(try await store.article(id: Sample.itemID(42)) != nil)
    }

    @Test("Article fields map across from the DTO")
    func fieldsMap() async throws {
        let store = try makeTestStore()
        let published = TestDate.daysAgo(3)
        let crawled = TestDate.daysAgo(1)

        try await store.upsert([
            Sample.item(
                id: Sample.itemID(1),
                feedID: "feed/7",
                title: "Headline",
                author: "Bill Toulas",
                url: "https://example.com/story",
                published: published,
                crawled: crawled,
                body: "<p>Body</p>"
            )
        ])

        let article = try #require(try await store.article(id: Sample.itemID(1)))
        #expect(article.feedID == "feed/7")
        #expect(article.title == "Headline")
        #expect(article.author == "Bill Toulas")
        #expect(article.url?.absoluteString == "https://example.com/story")
        #expect(abs(article.publishedAt.timeIntervalSince(published)) < 0.001)
        #expect(abs(article.crawledAt.timeIntervalSince(crawled)) < 0.001)
        #expect(article.contentHTML == "<p>Body</p>")
        #expect(article.extractedHTML == nil)
        #expect(article.aiSummary == nil)
    }

    @Test("An item without crawlTimeMsec falls back to its publish date")
    func missingCrawlTimeFallsBack() async throws {
        // FreshRSS always sends it. Without a fallback the article would have no
        // sync timestamp at all, which is worse than an imprecise one.
        let store = try makeTestStore()
        let published = TestDate.daysAgo(5)

        try await store.upsert([
            Sample.item(id: Sample.itemID(1), published: published, includeCrawlTime: false)
        ])

        let article = try #require(try await store.article(id: Sample.itemID(1)))
        #expect(abs(article.crawledAt.timeIntervalSince(published)) < 0.001)
    }

    // MARK: Read state

    @Test("Marking read and unread round-trips, and stamps readAt only on the transition")
    func setReadRoundTrips() async throws {
        let store = try makeTestStore()
        let id = Sample.itemID(1)
        try await store.upsert([Sample.item(id: id)])

        try await store.setRead(id, true)
        let afterRead = try #require(try await store.article(id: id))
        #expect(afterRead.isRead)
        let firstReadAt = try #require(afterRead.readAt)

        // Marking an already-read article read must not move the stamp.
        try await store.setRead(id, true)
        let again = try #require(try await store.article(id: id))
        #expect(again.readAt == firstReadAt)

        try await store.setRead(id, false)
        let afterUnread = try #require(try await store.article(id: id))
        #expect(!afterUnread.isRead)
        #expect(afterUnread.readAt == nil)
    }

    @Test("Read state can be set in bulk")
    func setReadInBulk() async throws {
        let store = try makeTestStore()
        let ids = (1...5).map { Sample.itemID(Int64($0)) }
        try await store.upsert(ids.map { Sample.item(id: $0) })

        try await store.setRead(Array(ids.prefix(3)), true)

        #expect(try await store.unreadIDs() == Set(ids.suffix(2)))
    }

    @Test("Setting read state on an id that isn't cached is a no-op, not an error")
    func setReadOnUnknownID() async throws {
        let store = try makeTestStore()
        try await store.setRead(Sample.itemID(99), true)
        #expect(try await store.articles(matching: ArticleQuery(readFilter: .all)).isEmpty)
    }

    // MARK: Reading position

    @Test("A reading position round trips and can be cleared")
    func readingProgressRoundTrips() async throws {
        let store = try makeTestStore()
        try await store.upsert([Sample.item(id: Sample.itemID(1))])
        #expect(try await store.article(id: Sample.itemID(1))?.readingProgress == nil)

        try await store.setReadingProgress(0.42, id: Sample.itemID(1))
        #expect(try await store.article(id: Sample.itemID(1))?.readingProgress == 0.42)

        try await store.setReadingProgress(nil, id: Sample.itemID(1))
        #expect(try await store.article(id: Sample.itemID(1))?.readingProgress == nil)
    }

    /// This is the value a later launch scrolls to, and there is no second
    /// chance to sanitise it: one out-of-range fraction stored would send every
    /// reopen of that article to the wrong place.
    // THREAT-MODEL I10
    @Test("A stored position is clamped to 0…1")
    func readingProgressIsClamped() async throws {
        let store = try makeTestStore()
        try await store.upsert([Sample.item(id: Sample.itemID(1))])

        try await store.setReadingProgress(1.8, id: Sample.itemID(1))
        #expect(try await store.article(id: Sample.itemID(1))?.readingProgress == 1)

        try await store.setReadingProgress(-3, id: Sample.itemID(1))
        #expect(try await store.article(id: Sample.itemID(1))?.readingProgress == 0)
    }

    /// The defect Issue 32 reported was losing your place. A sync that reset the
    /// position would lose it again on a timer, so `Article.apply` leaves it
    /// alone exactly as it leaves the extraction and the summary alone.
    @Test("A re-fetch of the same article keeps the reading position")
    func readingProgressSurvivesUpsert() async throws {
        let store = try makeTestStore()
        try await store.upsert([Sample.item(id: Sample.itemID(1), body: "<p>first</p>")])
        try await store.setReadingProgress(0.6, id: Sample.itemID(1))

        try await store.upsert([Sample.item(id: Sample.itemID(1), body: "<p>updated</p>")])

        let article = try #require(try await store.article(id: Sample.itemID(1)))
        #expect(article.contentHTML == "<p>updated</p>")
        #expect(article.readingProgress == 0.6)
    }

    @Test("A position written for an id that isn't cached is a no-op, not an error")
    func readingProgressOnUnknownID() async throws {
        let store = try makeTestStore()
        try await store.setReadingProgress(0.5, id: Sample.itemID(99))
        #expect(try await store.article(id: Sample.itemID(99)) == nil)
    }

    // MARK: Diff support

    @Test("existingIDs reports only what is cached, in either id form")
    func existingIDsAnswersTheDiff() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1)),
            Sample.item(id: Sample.itemID(2)),
        ])

        let asked = [
            Sample.itemID(1),
            Sample.decimalItemID(2),
            Sample.itemID(3),
        ]
        #expect(try await store.existingIDs(among: asked) == [Sample.itemID(1), Sample.itemID(2)])
        #expect(try await store.existingIDs(among: []).isEmpty)
    }

    // MARK: Rows

    @Test("Rows answer the same query as articles, in the same order")
    func rowsMatchArticles() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), published: TestDate.reference, body: "<p>first</p>"),
            Sample.item(
                id: Sample.itemID(2),
                published: TestDate.daysAgo(1),
                body: "<p>second</p>",
                isRead: true
            ),
        ])

        let query = ArticleQuery(readFilter: .all)
        let articles = try await store.articles(matching: query)
        let rows = try await store.rows(matching: query)

        #expect(rows.map(\.id) == articles.map(\.id))
        #expect(rows.map(\.isRead) == articles.map(\.isRead))
        #expect(rows.map(\.title) == articles.map(\.title))
    }

    /// The row fetch asks SwiftData for only the columns a row draws — except
    /// when a search is running, which reads the body to match against it. This
    /// is the test that would fail if that exception were dropped.
    @Test("A row search still matches on body text, not only on the title")
    func rowSearchReadsTheBody() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), title: "Untitled", body: "<p>a passkey story</p>"),
            Sample.item(id: Sample.itemID(2), title: "Untitled", body: "<p>something else</p>"),
        ])

        let rows = try await store.rows(
            matching: ArticleQuery(readFilter: .all, searchText: "passkey")
        )

        #expect(rows.map(\.id) == [Sample.itemID(1)])
    }

    @Test("Rows honour the read filter")
    func rowsHonourTheReadFilter() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), isRead: false),
            Sample.item(id: Sample.itemID(2), isRead: true),
        ])

        let unread = try await store.rows(matching: ArticleQuery(readFilter: .unread))
        #expect(unread.map(\.id) == [Sample.itemID(1)])
    }

    @Test("unreadIDs returns the long form, so it can be diffed against the server")
    func unreadIDsAreCanonical() async throws {
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.decimalItemID(1), isRead: false),
            Sample.item(id: Sample.decimalItemID(2), isRead: true),
        ])

        #expect(try await store.unreadIDs() == [Sample.itemID(1)])
    }

    // MARK: Unread counts

    @Test("Unread counts roll up per feed, per category and in total")
    func unreadCountsRollUp() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News"), Sample.folder("Empty")])
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/3", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/4", categoryID: nil),
        ])

        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/2"),
            Sample.item(id: Sample.itemID(2), feedID: "feed/2"),
            Sample.item(id: Sample.itemID(3), feedID: "feed/3"),
            Sample.item(id: Sample.itemID(4), feedID: "feed/3", isRead: true),
            Sample.item(id: Sample.itemID(5), feedID: "feed/4"),
        ])

        let counts = try await store.unreadCounts()
        #expect(counts.total == 4)
        #expect(counts.byFeed == ["feed/2": 2, "feed/3": 1, "feed/4": 1])
        // The empty category is absent rather than zero, and the uncategorized
        // feed contributes to the total without landing in any category.
        #expect(counts.byCategory == ["user/-/label/News": 3])
    }

    @Test("An empty store reports no unread anything")
    func unreadCountsOnEmptyStore() async throws {
        let store = try makeTestStore()
        #expect(try await store.unreadCounts() == UnreadCounts.empty)
    }

    @Test("An unread article whose feed has no row still counts")
    func unreadCountsIncludeArticlesWithoutAFeedRow() async throws {
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2")])
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/2"),
            Sample.item(id: Sample.itemID(2), feedID: "feed/9"),
            Sample.item(id: Sample.itemID(3), feedID: "feed/9", isRead: true),
        ])

        let counts = try await store.unreadCounts()
        #expect(counts.total == 2)
        #expect(counts.byFeed == ["feed/2": 1, "feed/9": 1])
    }

    @Test("unreadCount(inScope:) agrees with unreadIDs(inScope:) in every scope")
    func unreadCountMatchesUnreadIDs() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News"), Sample.folder("Empty")])
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/3", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/4", categoryID: nil),
        ])
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/2"),
            Sample.item(id: Sample.itemID(2), feedID: "feed/2", isRead: true),
            Sample.item(id: Sample.itemID(3), feedID: "feed/3"),
            Sample.item(id: Sample.itemID(4), feedID: "feed/4"),
        ])

        let expected: [(ArticleQuery.Scope, Int)] = [
            (.all, 3),
            (.category("user/-/label/News"), 2),
            (.feed("feed/2"), 1),
            (.feed("feed/4"), 1),
            // An empty category is zero, not everything.
            (.category("user/-/label/Empty"), 0),
        ]
        for (scope, count) in expected {
            #expect(try await store.unreadCount(inScope: scope) == count, "\(scope)")
            #expect(try await store.unreadIDs(inScope: scope).count == count, "\(scope)")
        }
    }
}
