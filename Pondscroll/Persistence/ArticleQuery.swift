//
//  ArticleQuery.swift
//  Pondscroll
//

import Foundation

/// What Pane 2 asks the store for.
///
/// A value type rather than a set of arguments so a list view can hold one,
/// mutate a single field when a bar button is tapped, and re-run the fetch.
nonisolated struct ArticleQuery: Sendable, Hashable {

    /// Which slice of the cache is in view.
    enum Scope: Sendable, Hashable {
        /// Every subscription.
        case all
        /// One category, by `FeedCategory.id` (`user/-/label/Technology`).
        case category(String)
        /// One feed, by `Feed.id` (`feed/123`).
        case feed(String)
    }

    /// The Pane 2 bottom-bar toggle.
    enum ReadFilter: Sendable, Hashable {
        case unread
        case all
    }

    /// Both orderings go by `publishedAt`, because that's what Pane 2's date
    /// headers group on. Sorting by `crawledAt` would put rows in an order the
    /// headers contradict.
    enum Sort: Sendable, Hashable {
        case newestFirst
        case oldestFirst
    }

    var scope: Scope
    var readFilter: ReadFilter
    /// Live filter over title and body. Empty means no filtering.
    var searchText: String
    var sort: Sort
    /// Ceiling on returned rows, applied after search. Nil for no ceiling.
    var limit: Int?

    init(
        scope: Scope = .all,
        readFilter: ReadFilter = .unread,
        searchText: String = "",
        sort: Sort = .newestFirst,
        limit: Int? = nil
    ) {
        self.scope = scope
        self.readFilter = readFilter
        self.searchText = searchText
        self.sort = sort
        self.limit = limit
    }

    /// Whitespace-only input is not a search — it would otherwise match nothing
    /// and read as a broken list.
    var normalizedSearchText: String? {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
