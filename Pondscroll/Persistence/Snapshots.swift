//
//  Snapshots.swift
//  Pondscroll
//

import Foundation

// Value copies of the `@Model` types, and the currency the store protocols deal
// in.
//
// SwiftData models are reference types bound to the `ModelContext` that vended
// them, and are not `Sendable`. Handing one across the store's actor boundary
// wouldn't compile under Swift 6, and passing a `PersistentIdentifier` instead
// would push refetching into every view. So the store reads inside its own
// context and returns these.
//
// The plan sketched `articles(matching:) -> [Article]`. This is that, with the
// concurrency hole closed — views still never touch a `ModelContext`.

// MARK: - Category

nonisolated struct CategorySnapshot: Sendable, Identifiable, Hashable {
    /// `user/-/label/Technology`.
    let id: String
    let name: String
    let isCollapsed: Bool
    let sortIndex: Int
}

// MARK: - Feed

nonisolated struct FeedSnapshot: Sendable, Identifiable, Hashable {
    /// `feed/123`.
    let id: String
    let title: String
    let siteURL: URL?
    let feedURL: URL?
    let iconURL: URL?
    let iconData: Data?
    let categoryID: String?
    let sortIndex: Int
}

// MARK: - Article

nonisolated struct ArticleSnapshot: Sendable, Identifiable, Hashable {
    /// GReader long form.
    let id: String
    let feedID: String
    let title: String
    let author: String?
    let url: URL?
    /// Display only — Pane 2 grouping and the Pane 3 header.
    let publishedAt: Date
    /// Sync and retention only.
    let crawledAt: Date
    let contentHTML: String
    let extractedHTML: String?
    let aiSummary: String?
    /// Which model wrote it, or nil without a summary.
    let aiSummaryEngine: SummaryEngine?
    let isRead: Bool
    let readAt: Date?
    /// Where the reader stopped, 0…1, or nil for an article never opened. Pane 3
    /// scrolls back to it on open; nothing else reads it.
    let readingProgress: Double?
}

/// What Pane 2 draws, and nothing it doesn't.

/// A second article type rather than a subset of `ArticleSnapshot`, because the
/// difference is the article's body and the list is up to 500 rows wide. A
/// snapshot carries `contentHTML`; publishing 500 of those to SwiftUI meant
/// handing it ~3 MB of HTML that no row renders, and assigning that array to
/// the list's observable property cost ~127 ms of main-actor time on every
/// reload — measured on an iPad Air with a 477-row list, where it was the whole
/// of the hitch on closing an article. The same assignment with rows costs
/// 0.7 ms.
///
/// Pane 3 still takes the full `ArticleSnapshot`: it is one article and it
/// needs the body.
nonisolated struct ArticleRow: Sendable, Identifiable, Hashable {
    /// GReader long form.
    let id: String
    let feedID: String
    let title: String
    /// The row's time, and what `ArticleGrouping` buckets by.
    let publishedAt: Date
    let isRead: Bool
}

// MARK: - Pending operation

nonisolated struct PendingOperationSnapshot: Sendable, Identifiable, Hashable {
    let id: UUID
    let kind: PendingOperationKind
    let targetID: String?
    let streamID: String?
    let beforeTimestamp: Date?
    let createdAt: Date
}

// MARK: - Unread counts

/// Unread totals derived from `Article`, never from the server's `unread-count`
/// endpoint — a full ids pull already yields exact counts, and the endpoint is
/// unsafe as a skip-the-pull pre-check.
nonisolated struct UnreadCounts: Sendable, Equatable {
    /// Keyed by `Feed.id`. Feeds with nothing unread are absent.
    let byFeed: [String: Int]
    /// Keyed by `FeedCategory.id`, summed over the category's feeds.
    let byCategory: [String: Int]
    let total: Int

    static let empty = UnreadCounts(byFeed: [:], byCategory: [:], total: 0)
}

// MARK: - Model conversion

extension FeedCategory {
    var snapshot: CategorySnapshot {
        CategorySnapshot(id: id, name: name, isCollapsed: isCollapsed, sortIndex: sortIndex)
    }
}

extension Feed {
    var snapshot: FeedSnapshot {
        FeedSnapshot(
            id: id,
            title: title,
            siteURL: siteURL,
            feedURL: feedURL,
            iconURL: iconURL,
            iconData: iconData,
            categoryID: categoryID,
            sortIndex: sortIndex
        )
    }
}

extension Article {
    var snapshot: ArticleSnapshot {
        ArticleSnapshot(
            id: id,
            feedID: feedID,
            title: title,
            author: author,
            url: url,
            publishedAt: publishedAt,
            crawledAt: crawledAt,
            contentHTML: contentHTML,
            extractedHTML: extractedHTML,
            aiSummary: aiSummary,
            aiSummaryEngine: aiSummary.map { _ in
                aiSummaryEngine.flatMap(SummaryEngine.init(rawValue:)) ?? .onDevice
            },
            isRead: isRead,
            readAt: readAt,
            readingProgress: readingProgress
        )
    }
}

extension Article {
    var row: ArticleRow {
        ArticleRow(
            id: id,
            feedID: feedID,
            title: title,
            publishedAt: publishedAt,
            isRead: isRead
        )
    }
}

extension ArticleSnapshot {
    /// The sticky article arrives as a full snapshot — `article(id:)` is the
    /// reader's fetch — and is spliced into a list of rows.
    var row: ArticleRow {
        ArticleRow(
            id: id,
            feedID: feedID,
            title: title,
            publishedAt: publishedAt,
            isRead: isRead
        )
    }
}

extension PendingOperation {
    /// Nil if the stored raw kind isn't one this build understands — a row
    /// written by a newer version is skipped rather than crashing the drain.
    var snapshot: PendingOperationSnapshot? {
        guard let kind else { return nil }
        return PendingOperationSnapshot(
            id: id,
            kind: kind,
            targetID: targetID,
            streamID: streamID,
            beforeTimestamp: beforeTimestamp,
            createdAt: createdAt
        )
    }
}
