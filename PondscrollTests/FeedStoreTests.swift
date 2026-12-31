//
//  FeedStoreTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Feed store — categories and subscriptions")
struct FeedStoreTests {

    // MARK: Categories from tag/list

    @Test("Only folders become categories, not user tags")
    func userTagsAreNotCategories() async throws {
        // FreshRSS returns per-article user labels under the same
        // `user/-/label/…` shape as folders. Filtering on the shape alone puts
        // every tag the user has ever applied into the sidebar.
        let store = try makeTestStore()

        try await store.replaceCategories(from: [
            TagDTO(id: StreamID.readingList.rawValue, type: nil),
            TagDTO(id: StreamID.starred.rawValue, type: nil),
            TagDTO(id: "user/-/state/org.freshrss/important", type: nil),
            Sample.folder("News"),
            Sample.userTag("Security"),
            Sample.folder("Tech"),
            Sample.userTag("To read"),
        ])

        let names = try await store.categories().map(\.name).sorted()
        #expect(names == ["News", "Tech"])
    }

    @Test("The recorded tag/list payload produces its four folders")
    func liveFixtureProducesFolders() async throws {
        let store = try makeTestStore()
        let tags = try JSONDecoder().decode(TagListDTO.self, from: Fixture.data("tag-list")).tags

        try await store.replaceCategories(from: tags)

        let categories = try await store.categories()
        #expect(categories.map(\.name).sorted()
                == ["Category 1", "Category&3", "Category,2", "Uncategorized"])
        // Names go in raw. Escaping happens once, at request-build time.
        #expect(categories.contains { $0.id == "user/-/label/Category&3" })
    }

    @Test("Refreshing categories preserves the sidebar's collapsed state")
    func collapsedStateSurvivesRefresh() async throws {
        // The server has no idea whether a folder is open, so a refresh must not
        // silently expand everything the user closed.
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News")])
        try await store.setCollapsed(true, categoryID: "user/-/label/News")

        try await store.replaceCategories(from: [Sample.folder("News"), Sample.folder("Tech")])

        let news = try #require(try await store.categories().first { $0.name == "News" })
        #expect(news.isCollapsed)
    }

    @Test("A folder deleted on the server disappears locally")
    func removedCategoryIsDeleted() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News"), Sample.folder("Tech")])

        try await store.replaceCategories(from: [Sample.folder("News")])

        #expect(try await store.categories().map(\.name) == ["News"])
    }

    @Test("Category order follows the payload")
    func categoryOrderFollowsPayload() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [
            Sample.folder("Zebra"),
            Sample.folder("Apple"),
        ])
        #expect(try await store.categories().map(\.name) == ["Zebra", "Apple"])
    }

    // MARK: Feeds from subscription/list

    @Test("Subscriptions map to feeds with their category and URLs")
    func subscriptionsMap() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News")])
        try await store.replaceFeeds(from: [
            Sample.subscription(
                id: "feed/2",
                title: "Ars Technica",
                categoryID: "user/-/label/News",
                feedURL: "https://feeds.arstechnica.com/arstechnica/index",
                siteURL: "https://arstechnica.com/",
                iconURL: "https://rss.pickysysadmin.ca/f.php?h=91256abf"
            )
        ])

        let feed = try #require(try await store.feeds().first)
        #expect(feed.id == "feed/2")
        #expect(feed.title == "Ars Technica")
        #expect(feed.feedURL?.host() == "feeds.arstechnica.com")
        #expect(feed.siteURL?.absoluteString == "https://arstechnica.com/")
        #expect(feed.iconURL?.host() == "rss.pickysysadmin.ca")
        #expect(feed.categoryID == "user/-/label/News")
        // The API only ever hands over a URL, never bytes.
        #expect(feed.iconData == nil)
    }

    @Test("A feed the server files nowhere gets a nil categoryID")
    func uncategorizedFeed() async throws {
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/9", categoryID: nil)])
        #expect(try await store.feeds().first?.categoryID == nil)
    }

    @Test("Feeds can be listed by category")
    func feedsByCategory() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News"), Sample.folder("Tech")])
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/3", categoryID: "user/-/label/Tech"),
            Sample.subscription(id: "feed/4", categoryID: "user/-/label/News"),
        ])

        let news = try await store.feeds(inCategory: "user/-/label/News")
        #expect(news.map(\.id) == ["feed/2", "feed/4"])
        #expect(try await store.feeds(inCategory: "user/-/label/Nope").isEmpty)
    }

    @Test("Refreshing feeds keeps the cached favicon")
    func iconDataSurvivesRefresh() async throws {
        // Re-downloading every favicon on every sync would be a lot of requests
        // for an image that almost never moves.
        let store = try makeTestStore()
        let subscription = Sample.subscription(id: "feed/2", iconURL: "https://example.com/a.ico")
        try await store.replaceFeeds(from: [subscription])
        try await store.setIconData(Data([0xFF, 0xD8]), feedID: "feed/2")

        try await store.replaceFeeds(from: [subscription])

        #expect(try await store.feeds().first?.iconData == Data([0xFF, 0xD8]))
    }

    @Test("A changed icon URL drops the cached favicon")
    func changedIconURLClearsCachedIcon() async throws {
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2", iconURL: "https://example.com/a.ico")])
        try await store.setIconData(Data([0xFF, 0xD8]), feedID: "feed/2")

        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2", iconURL: "https://example.com/b.ico")])

        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconURL?.absoluteString == "https://example.com/b.ico")
        #expect(feed.iconData == nil)
    }

    @Test("Moving a feed between categories is reflected")
    func feedMovesCategory() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News"), Sample.folder("Tech")])
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2", categoryID: "user/-/label/News")])

        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2", categoryID: "user/-/label/Tech")])

        #expect(try await store.feeds().first?.categoryID == "user/-/label/Tech")
        #expect(try await store.feeds(inCategory: "user/-/label/News").isEmpty)
    }

    @Test("An unsubscribed feed takes its articles with it")
    func removedFeedDeletesItsArticles() async throws {
        // Left behind, those articles would be unreachable from Pane 1 yet still
        // counted and still occupying the cache.
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2"),
            Sample.subscription(id: "feed/3"),
        ])
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/2"),
            Sample.item(id: Sample.itemID(2), feedID: "feed/3"),
        ])

        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/3")])

        let remaining = try await store.articles(matching: ArticleQuery(readFilter: .all))
        #expect(remaining.map(\.id) == [Sample.itemID(2)])
        #expect(try await store.unreadCounts().total == 1)
    }

    // THREAT-MODEL I22
    @Test("An empty subscription list is refused, not applied")
    func emptySubscriptionListIsRefused() async throws {
        // The one response shape that would otherwise name no feed and so delete
        // every one of them, taking the whole article cache with it. A server
        // answering `200 {"subscriptions":[]}` is likelier to be failing than to
        // be reporting an empty account.
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("News")])
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/3"),
        ])
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/2"),
            Sample.item(id: Sample.itemID(2), feedID: "feed/3"),
        ])

        try await store.replaceFeeds(from: [])

        #expect(try await store.feeds().map(\.id) == ["feed/2", "feed/3"])
        #expect(try await store.articles(matching: ArticleQuery(readFilter: .all)).count == 2)
        #expect(try await store.unreadCounts().total == 2)
    }

    @Test("A non-empty list still removes the feeds it leaves out")
    func guardDoesNotBlockARealUnsubscribe() async throws {
        // The empty-list guard is deliberately not a ratio guard: dropping all
        // but one of three feeds is a real unsubscribe and has to go through.
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2"),
            Sample.subscription(id: "feed/3"),
            Sample.subscription(id: "feed/4"),
        ])

        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/4")])

        #expect(try await store.feeds().map(\.id) == ["feed/4"])
    }

    @Test("The recorded subscription/list payload maps its three feeds")
    func liveFixtureMapsFeeds() async throws {
        let store = try makeTestStore()
        let subscriptions = try JSONDecoder()
            .decode(SubscriptionListDTO.self, from: Fixture.data("subscription-list"))
            .subscriptions

        try await store.replaceFeeds(from: subscriptions)

        let feeds = try await store.feeds()
        #expect(feeds.map(\.id) == ["feed/2", "feed/3", "feed/4"])
        #expect(feeds.map(\.categoryID) == [
            "user/-/label/Category 1",
            "user/-/label/Category 1",
            "user/-/label/Category,2",
        ])
    }
}
