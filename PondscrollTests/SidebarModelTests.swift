//
//  SidebarModelTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Sidebar — Pane 1's tree and counts")
struct SidebarModelTests {

    // MARK: Assembly

    private func snapshot(
        _ id: String,
        title: String = "Feed",
        category: String? = nil
    ) -> FeedSnapshot {
        FeedSnapshot(
            id: id,
            title: title,
            siteURL: nil,
            feedURL: nil,
            iconURL: nil,
            iconData: nil,
            categoryID: category,
            sortIndex: 0
        )
    }

    @Test("Feeds nest under the category the server filed them in")
    func feedsNestUnderCategories() {
        let rows = SidebarModel.build(
            categories: [
                CategorySnapshot(id: "user/-/label/Tech", name: "Tech", isCollapsed: false, sortIndex: 0),
                CategorySnapshot(id: "user/-/label/News", name: "News", isCollapsed: false, sortIndex: 1),
            ],
            feeds: [
                snapshot("feed/1", title: "Ars", category: "user/-/label/Tech"),
                snapshot("feed/2", title: "Krebs", category: "user/-/label/Tech"),
                snapshot("feed/3", title: "BC", category: "user/-/label/News"),
            ],
            counts: .empty
        )

        #expect(rows.map(\.name) == ["Tech", "News"])
        #expect(rows[0].feeds.map(\.title) == ["Ars", "Krebs"])
        #expect(rows[1].feeds.map(\.title) == ["BC"])
    }

    @Test("Every count on the screen comes from unreadCounts()")
    func countsComeFromTheStore() {
        // Never the server's `unread-count`: one article read and one arriving
        // leaves its total unchanged, so a sidebar driven off it drifts away
        // from the article list beside it.
        let counts = UnreadCounts(
            byFeed: ["feed/1": 3, "feed/2": 4],
            byCategory: ["user/-/label/Tech": 7],
            total: 7
        )

        let rows = SidebarModel.build(
            categories: [
                CategorySnapshot(id: "user/-/label/Tech", name: "Tech", isCollapsed: false, sortIndex: 0)
            ],
            feeds: [
                snapshot("feed/1", category: "user/-/label/Tech"),
                snapshot("feed/2", category: "user/-/label/Tech"),
            ],
            counts: counts
        )

        #expect(rows[0].unreadCount == 7)
        #expect(rows[0].feeds.map(\.unreadCount) == [3, 4])
    }

    @Test("A category with no feeds renders with a zero count")
    func emptyCategoryStillRenders() {
        // The dev account has one on purpose. Absent from `byCategory` means
        // nothing unread, not missing data.
        let rows = SidebarModel.build(
            categories: [
                CategorySnapshot(id: "user/-/label/Empty", name: "Empty", isCollapsed: false, sortIndex: 0)
            ],
            feeds: [],
            counts: .empty
        )

        #expect(rows.count == 1)
        #expect(rows[0].feeds.isEmpty)
        #expect(rows[0].unreadCount == 0)
    }

    @Test("A feed filed under no folder isn't nested anywhere")
    func uncategorizedFeedIsNotNested() {
        let rows = SidebarModel.build(
            categories: [
                CategorySnapshot(id: "user/-/label/Tech", name: "Tech", isCollapsed: false, sortIndex: 0)
            ],
            feeds: [snapshot("feed/9", title: "Loose", category: nil)],
            counts: .empty
        )

        #expect(rows[0].feeds.isEmpty)
    }

    // MARK: Loading

    @MainActor
    @Test("Loading builds the tree, the loose feeds and the total")
    func loadBuildsEverything() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("Tech")])
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/1", title: "Ars", categoryID: "user/-/label/Tech"),
            Sample.subscription(id: "feed/9", title: "Loose"),
        ])
        try await store.upsert([
            Sample.item(id: Sample.itemID(1), feedID: "feed/1"),
            Sample.item(id: Sample.itemID(2), feedID: "feed/1"),
            Sample.item(id: Sample.itemID(3), feedID: "feed/9"),
        ])

        let model = SidebarModel(feeds: store, articles: store)
        await model.load()

        #expect(model.loadFailure == nil)
        #expect(model.totalUnread == 3)
        #expect(model.categories.map(\.name) == ["Tech"])
        #expect(model.categories[0].unreadCount == 2)
        #expect(model.uncategorizedFeeds.map(\.title) == ["Loose"])
        #expect(model.uncategorizedFeeds[0].unreadCount == 1)
        // The favicon loader works off these.
        #expect(model.feedSnapshots.count == 2)
        // Pane 2's rows and the reader's byline look feeds up by id.
        #expect(model.feedsByID.keys.sorted() == ["feed/1", "feed/9"])
        #expect(model.feedsByID["feed/9"]?.title == "Loose")
    }

    @MainActor
    @Test("Disclosure state round-trips through the store and survives a refresh")
    func collapsedStateIsPersisted() async throws {
        // Held in the store rather than in view state because a category refresh
        // replaces the row — `replaceCategories` carries `isCollapsed` across for
        // exactly this reason.
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("Tech")])

        let model = SidebarModel(feeds: store, articles: store)
        await model.load()
        #expect(model.categories[0].isCollapsed == false)

        await model.setCollapsed(true, categoryID: "user/-/label/Tech")
        #expect(model.categories[0].isCollapsed)

        // A server refresh, then a fresh model reading the same store.
        try await store.replaceCategories(from: [Sample.folder("Tech"), Sample.folder("News")])
        let reloaded = SidebarModel(feeds: store, articles: store)
        await reloaded.load()

        let tech = try #require(reloaded.categories.first { $0.name == "Tech" })
        #expect(tech.isCollapsed)
    }

    // MARK: Visibility

    private func feedRow(_ id: String, unread: Int) -> SidebarModel.FeedRow {
        SidebarModel.FeedRow(id: id, title: id, iconData: nil, unreadCount: unread)
    }

    private func categoryRow(
        _ id: String,
        unread: Int,
        feeds: [SidebarModel.FeedRow] = []
    ) -> SidebarModel.CategoryRow {
        SidebarModel.CategoryRow(
            id: id,
            name: id,
            isCollapsed: false,
            unreadCount: unread,
            feeds: feeds
        )
    }

    @Test("The unread filter hides feeds and categories with nothing unread")
    func unreadOnlyHidesReadRows() {
        let rows = [
            categoryRow("Tech", unread: 3, feeds: [
                feedRow("feed/1", unread: 3),
                feedRow("feed/2", unread: 0),
            ]),
            categoryRow("Empty Shelf", unread: 0),
        ]

        let visible = SidebarModel.visible(categories: rows, unreadOnly: true, pinning: nil)

        #expect(visible.map(\.id) == ["Tech"])
        #expect(visible[0].feeds.map(\.id) == ["feed/1"])
    }

    @Test("The show-all filter hides nothing")
    func showAllKeepsEveryRow() {
        let rows = [
            categoryRow("Tech", unread: 0, feeds: [feedRow("feed/1", unread: 0)]),
            categoryRow("Empty Shelf", unread: 0),
        ]

        let visible = SidebarModel.visible(categories: rows, unreadOnly: false, pinning: nil)

        #expect(visible.map(\.id) == ["Tech", "Empty Shelf"])
        #expect(visible[0].feeds.count == 1)
    }

    @Test("The selected feed stays on screen after its last article is read")
    func selectedFeedIsPinned() {
        let rows = [
            categoryRow("Tech", unread: 0, feeds: [
                feedRow("feed/1", unread: 0),
                feedRow("feed/2", unread: 0),
            ])
        ]

        // Reading a feed empty must not pull its row out from under Pane 2 —
        // that's the only way back to the scope still being shown.
        let visible = SidebarModel.visible(
            categories: rows,
            unreadOnly: true,
            pinning: .feed("feed/1")
        )

        #expect(visible.map(\.id) == ["Tech"])
        #expect(visible[0].feeds.map(\.id) == ["feed/1"])
    }

    @Test("The selected category stays on screen with nothing unread left")
    func selectedCategoryIsPinned() {
        let rows = [categoryRow("Tech", unread: 0), categoryRow("News", unread: 0)]

        let visible = SidebarModel.visible(
            categories: rows,
            unreadOnly: true,
            pinning: .category("Tech")
        )

        #expect(visible.map(\.id) == ["Tech"])
    }

    @Test("Loose feeds follow the same rule as nested ones")
    func uncategorizedFeedsAreFiltered() {
        let feeds = [
            feedRow("feed/1", unread: 2),
            feedRow("feed/2", unread: 0),
            feedRow("feed/3", unread: 0),
        ]

        let visible = SidebarModel.visible(
            feeds: feeds,
            unreadOnly: true,
            pinning: .feed("feed/3")
        )

        #expect(visible.map(\.id) == ["feed/1", "feed/3"])
    }

    @MainActor
    @Test("The model's visibility reads the tree it last loaded")
    func visibilityRunsOverTheLoadedTree() async throws {
        let store = try makeTestStore()
        try await store.replaceCategories(from: [Sample.folder("Tech")])
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/1", title: "Ars", categoryID: "user/-/label/Tech"),
            Sample.subscription(id: "feed/2", title: "Verge", categoryID: "user/-/label/Tech"),
        ])
        try await store.upsert([Sample.item(id: Sample.itemID(1), feedID: "feed/1")])

        let model = SidebarModel(feeds: store, articles: store)
        await model.load()

        let filtered = model.visibleCategories(unreadOnly: true, pinning: nil)
        #expect(filtered.count == 1)
        #expect(filtered[0].feeds.map(\.id) == ["feed/1"])
        #expect(model.visibleCategories(unreadOnly: false, pinning: nil)[0].feeds.count == 2)
    }
}
