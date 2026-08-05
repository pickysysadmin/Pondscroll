//
//  ArticleQueryTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Every scope × read-filter combination Pane 2 can produce, plus search and
/// sort.
@Suite("Article store — querying")
struct ArticleQueryTests {

    /// Two categories, three feeds, six articles.
    ///
    /// | id | feed | category | read |
    /// |----|------|----------|------|
    /// | 1  | 2    | News     | no   |
    /// | 2  | 2    | News     | yes  |
    /// | 3  | 3    | News     | no   |
    /// | 4  | 4    | Tech     | no   |
    /// | 5  | 4    | Tech     | yes  |
    /// | 6  | 4    | Tech     | no   |
    ///
    /// `Empty` is a category with no feeds — the dev instance has one on
    /// purpose, so it gets covered here too.
    private func populatedStore() async throws -> SwiftDataStore {
        let store = try makeTestStore()

        try await store.replaceCategories(from: [
            Sample.folder("News"),
            Sample.folder("Tech"),
            Sample.folder("Empty"),
        ])
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/3", categoryID: "user/-/label/News"),
            Sample.subscription(id: "feed/4", categoryID: "user/-/label/Tech"),
        ])

        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/2", title: "Alpha",
                        published: TestDate.daysAgo(1), body: "keyword in body"),
            Sample.item(id: Sample.itemID(2), feedID: "feed/2", title: "Bravo",
                        published: TestDate.daysAgo(2), isRead: true),
            Sample.item(id: Sample.itemID(3), feedID: "feed/3", title: "Charlie keyword",
                        published: TestDate.daysAgo(3)),
            Sample.item(id: Sample.itemID(4), feedID: "feed/4", title: "Delta",
                        published: TestDate.daysAgo(4)),
            Sample.item(id: Sample.itemID(5), feedID: "feed/4", title: "Echo",
                        published: TestDate.daysAgo(5), isRead: true),
            Sample.item(id: Sample.itemID(6), feedID: "feed/4", title: "Foxtrot",
                        published: TestDate.daysAgo(6)),
        ])

        return store
    }

    private func titles(
        _ store: SwiftDataStore,
        _ query: ArticleQuery
    ) async throws -> [String] {
        try await store.articles(matching: query).map(\.title)
    }

    // MARK: Scope × read filter

    @Test("All feeds, unread only")
    func allUnread() async throws {
        let store = try await populatedStore()
        let result = try await titles(store, ArticleQuery(scope: .all, readFilter: .unread))
        #expect(result == ["Alpha", "Charlie keyword", "Delta", "Foxtrot"])
    }

    @Test("All feeds, every article")
    func allArticles() async throws {
        let store = try await populatedStore()
        let result = try await titles(store, ArticleQuery(scope: .all, readFilter: .all))
        #expect(result == ["Alpha", "Bravo", "Charlie keyword", "Delta", "Echo", "Foxtrot"])
    }

    @Test("One category, unread only")
    func categoryUnread() async throws {
        let store = try await populatedStore()
        let query = ArticleQuery(scope: .category("user/-/label/News"), readFilter: .unread)
        #expect(try await titles(store, query) == ["Alpha", "Charlie keyword"])
    }

    @Test("One category, every article")
    func categoryAll() async throws {
        let store = try await populatedStore()
        let query = ArticleQuery(scope: .category("user/-/label/Tech"), readFilter: .all)
        #expect(try await titles(store, query) == ["Delta", "Echo", "Foxtrot"])
    }

    @Test("One feed, unread only")
    func feedUnread() async throws {
        let store = try await populatedStore()
        let query = ArticleQuery(scope: .feed("feed/4"), readFilter: .unread)
        #expect(try await titles(store, query) == ["Delta", "Foxtrot"])
    }

    @Test("One feed, every article")
    func feedAll() async throws {
        let store = try await populatedStore()
        let query = ArticleQuery(scope: .feed("feed/2"), readFilter: .all)
        #expect(try await titles(store, query) == ["Alpha", "Bravo"])
    }

    @Test("A category with no feeds yields nothing, not everything")
    func emptyCategoryYieldsNothing() async throws {
        // The scope resolves to an empty feed list, which must read as "match
        // nothing" rather than as "no restriction".
        let store = try await populatedStore()
        let query = ArticleQuery(scope: .category("user/-/label/Empty"), readFilter: .all)
        #expect(try await titles(store, query).isEmpty)
    }

    @Test("An unknown scope yields nothing")
    func unknownScopeYieldsNothing() async throws {
        let store = try await populatedStore()
        #expect(try await titles(store, ArticleQuery(scope: .feed("feed/99"), readFilter: .all)).isEmpty)
        #expect(try await titles(store, ArticleQuery(scope: .category("user/-/label/Nope"), readFilter: .all)).isEmpty)
    }

    // MARK: Sort

    @Test("Sorting runs on publishedAt, in both directions")
    func sortOrder() async throws {
        let store = try await populatedStore()

        let newest = try await titles(store, ArticleQuery(readFilter: .all, sort: .newestFirst))
        let oldest = try await titles(store, ArticleQuery(readFilter: .all, sort: .oldestFirst))
        #expect(newest == oldest.reversed())
        #expect(newest.first == "Alpha")
    }

    @Test("Sorting ignores crawledAt, because Pane 2's date headers group on publishedAt")
    func sortIgnoresCrawlTime() async throws {
        // Rows ordered by crawl time under headers grouped by publish date would
        // put articles under the wrong header.
        let store = try makeTestStore()
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), title: "Published first",
                        published: TestDate.daysAgo(10), crawled: TestDate.daysAgo(1)),
            Sample.item(id: Sample.itemID(2), title: "Published second",
                        published: TestDate.daysAgo(1), crawled: TestDate.daysAgo(10)),
        ])

        #expect(try await titles(store, ArticleQuery(readFilter: .all)) == ["Published second", "Published first"])
    }

    // MARK: Search

    @Test("Search matches titles and bodies")
    func searchMatchesTitleAndBody() async throws {
        let store = try await populatedStore()
        let query = ArticleQuery(readFilter: .all, searchText: "keyword")
        // Alpha carries it in the body, Charlie in the title.
        #expect(try await titles(store, query) == ["Alpha", "Charlie keyword"])
    }

    @Test("Search is case- and diacritic-insensitive")
    func searchIsInsensitive() async throws {
        let store = try makeTestStore()
        try await store.upsert([Sample.item(id: Sample.itemID(1), title: "Café Résumé")])

        #expect(try await titles(store, ArticleQuery(readFilter: .all, searchText: "cafe")) == ["Café Résumé"])
        #expect(try await titles(store, ArticleQuery(readFilter: .all, searchText: "RESUME")) == ["Café Résumé"])
    }

    @Test("Search stays inside the current scope and read filter")
    func searchRespectsScope() async throws {
        let store = try await populatedStore()

        let scoped = ArticleQuery(
            scope: .feed("feed/2"),
            readFilter: .all,
            searchText: "keyword"
        )
        #expect(try await titles(store, scoped) == ["Alpha"])

        let unreadOnly = ArticleQuery(
            scope: .category("user/-/label/News"),
            readFilter: .unread,
            searchText: "keyword"
        )
        #expect(try await titles(store, unreadOnly) == ["Alpha", "Charlie keyword"])
    }

    @Test("Whitespace-only search text is not a search")
    func blankSearchIsNoSearch() async throws {
        let store = try await populatedStore()
        let query = ArticleQuery(readFilter: .all, searchText: "   \n ")
        #expect(try await titles(store, query).count == 6)
    }

    @Test("A search matching nothing returns nothing")
    func searchWithNoMatches() async throws {
        let store = try await populatedStore()
        #expect(try await titles(store, ArticleQuery(readFilter: .all, searchText: "zulu")).isEmpty)
    }

    // MARK: Limit

    @Test("A limit caps results, before and after search")
    func limitCaps() async throws {
        let store = try await populatedStore()

        #expect(try await titles(store, ArticleQuery(readFilter: .all, limit: 2)) == ["Alpha", "Bravo"])

        // With a search the limit has to apply to matches, not to candidates —
        // capping the fetch first would drop matches that sort late.
        let searched = ArticleQuery(readFilter: .all, searchText: "keyword", limit: 1)
        #expect(try await titles(store, searched) == ["Alpha"])
    }
}
