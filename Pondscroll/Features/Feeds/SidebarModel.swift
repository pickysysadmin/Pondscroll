//
//  SidebarModel.swift
//  Pondscroll
//

import Foundation

/// The tree Pane 1 draws, assembled from the store protocols.
///
/// **No `@Query`.** The sidebar needs a category's feeds and a join across
/// articles for the counts, neither of which a `@Query` expresses without a
/// `ModelContext` in the view. Everything here goes through `FeedStore` and
/// `ArticleStore`, so the repository seam stays intact and this file has no
/// SwiftData import. The cost is that reloads are explicit — `load()` is called
/// after a sync, after a favicon lands, and after a disclosure toggle.
@MainActor
@Observable
final class SidebarModel {

    /// One feed row, with its unread count already resolved.
    nonisolated struct FeedRow: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let iconData: Data?
        let unreadCount: Int
    }

    /// One category row and the feeds nested beneath it.
    nonisolated struct CategoryRow: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let isCollapsed: Bool
        let unreadCount: Int
        let feeds: [FeedRow]
    }

    private(set) var categories: [CategoryRow] = []
    /// Feeds the server files under no folder. FreshRSS allows it, and without
    /// this they'd be invisible while still counting toward the total.
    private(set) var uncategorizedFeeds: [FeedRow] = []
    private(set) var totalUnread = 0
    /// Raw feed snapshots, kept so the favicon loader knows what's missing bytes.
    private(set) var feedSnapshots: [FeedSnapshot] = []
    /// The same snapshots by id, for the feed title and favicon on every Pane 2
    /// row and the reader's byline. Built once per load rather than per lookup:
    /// a row used to rebuild it three times over (issue #93).
    private(set) var feedsByID: [String: FeedSnapshot] = [:]
    private(set) var loadFailure: String?
    private(set) var hasLoaded = false

    private let feeds: any FeedStore
    private let articles: any ArticleStore

    init(feeds: any FeedStore, articles: any ArticleStore) {
        self.feeds = feeds
        self.articles = articles
    }

    /// Rebuilds the whole tree from the cache.
    ///
    /// **Every count on screen comes from the one `unreadCounts()` call** — per
    /// feed, per category and the total. The server's `unread-count` endpoint is
    /// never consulted: one article read and one arriving leaves its total
    /// unchanged, so a sidebar driven off it drifts away from the article list
    /// sitting next to it.
    func load() async {
        do {
            let categorySnapshots = try await feeds.categories()
            let feedSnapshots = try await feeds.feeds()
            let counts = try await articles.unreadCounts()

            self.feedSnapshots = feedSnapshots
            self.feedsByID = Dictionary(
                feedSnapshots.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            self.categories = Self.build(
                categories: categorySnapshots,
                feeds: feedSnapshots,
                counts: counts
            )
            self.uncategorizedFeeds = feedSnapshots
                .filter { $0.categoryID == nil }
                .map { Self.row(for: $0, counts: counts) }
            self.totalUnread = counts.total
            self.loadFailure = nil
        } catch {
            self.loadFailure = error.localizedDescription
        }
        hasLoaded = true
    }

    /// Flips a category's disclosure and persists it.
    ///
    /// Written through `setCollapsed(_:categoryID:)` rather than held in view
    /// state, because a category refresh replaces the row and local-only state
    /// has to survive that — `replaceCategories` carries `isCollapsed` across
    /// for exactly this reason.
    func setCollapsed(_ isCollapsed: Bool, categoryID: String) async {
        // Applied locally first so the disclosure animates on the tap rather
        // than a store round trip later.
        categories = categories.map { row in
            row.id == categoryID
                ? CategoryRow(
                    id: row.id,
                    name: row.name,
                    isCollapsed: isCollapsed,
                    unreadCount: row.unreadCount,
                    feeds: row.feeds
                )
                : row
        }

        do {
            try await feeds.setCollapsed(isCollapsed, categoryID: categoryID)
        } catch {
            loadFailure = error.localizedDescription
            await load()
        }
    }

    // MARK: - Visibility

    /// The categories Pane 1 draws for Pane 2's current read filter.
    ///
    /// Filtering happens here rather than in `load()`: the toggle then costs no
    /// store round trip, and every count on screen still comes from the one
    /// `unreadCounts()` call `load()` made.
    func visibleCategories(
        unreadOnly: Bool,
        pinning selection: ArticleQuery.Scope?
    ) -> [CategoryRow] {
        Self.visible(categories: categories, unreadOnly: unreadOnly, pinning: selection)
    }

    func visibleUncategorizedFeeds(
        unreadOnly: Bool,
        pinning selection: ArticleQuery.Scope?
    ) -> [FeedRow] {
        Self.visible(feeds: uncategorizedFeeds, unreadOnly: unreadOnly, pinning: selection)
    }

    /// A category survives on its own unread count, on being what Pane 2 is
    /// showing, or on still having a visible feed under it — the last one is
    /// what keeps a pinned feed reachable inside an otherwise-read category.
    nonisolated static func visible(
        categories: [CategoryRow],
        unreadOnly: Bool,
        pinning selection: ArticleQuery.Scope?
    ) -> [CategoryRow] {
        guard unreadOnly else { return categories }
        return categories.compactMap { category in
            let feeds = visible(feeds: category.feeds, unreadOnly: true, pinning: selection)
            guard category.unreadCount > 0
                || selection == .category(category.id)
                || !feeds.isEmpty
            else { return nil }

            return CategoryRow(
                id: category.id,
                name: category.name,
                isCollapsed: category.isCollapsed,
                unreadCount: category.unreadCount,
                feeds: feeds
            )
        }
    }

    /// The selected feed is kept whatever its count. Reading the last article in
    /// a feed otherwise pulls its row out from under Pane 2, which is still
    /// showing that feed — and takes the way back to it with it.
    nonisolated static func visible(
        feeds: [FeedRow],
        unreadOnly: Bool,
        pinning selection: ArticleQuery.Scope?
    ) -> [FeedRow] {
        guard unreadOnly else { return feeds }
        return feeds.filter { $0.unreadCount > 0 || selection == .feed($0.id) }
    }

    // MARK: - Assembly

    /// Pure tree assembly, so the grouping and count rules are testable without
    /// a store.
    nonisolated static func build(
        categories: [CategorySnapshot],
        feeds: [FeedSnapshot],
        counts: UnreadCounts
    ) -> [CategoryRow] {
        // One pass over the feeds rather than a `feeds(inCategory:)` call per
        // category: same protocol, one round trip, and it's also the only way to
        // find the feeds the server files nowhere.
        var byCategory: [String: [FeedSnapshot]] = [:]
        for feed in feeds {
            guard let categoryID = feed.categoryID else { continue }
            byCategory[categoryID, default: []].append(feed)
        }

        return categories.map { category in
            CategoryRow(
                id: category.id,
                name: category.name,
                isCollapsed: category.isCollapsed,
                // Absent from `byCategory` means nothing unread, not missing
                // data — an empty category is a real thing on the dev account.
                unreadCount: counts.byCategory[category.id] ?? 0,
                feeds: (byCategory[category.id] ?? []).map { row(for: $0, counts: counts) }
            )
        }
    }

    nonisolated static func row(for feed: FeedSnapshot, counts: UnreadCounts) -> FeedRow {
        FeedRow(
            id: feed.id,
            title: feed.title,
            iconData: feed.iconData,
            unreadCount: counts.byFeed[feed.id] ?? 0
        )
    }
}
