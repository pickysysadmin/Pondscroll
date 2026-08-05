//
//  Stores.swift
//  Pondscroll
//

import Foundation

/// The persistence seam.
///
/// Views and the sync engine depend on these protocols, never on
/// `ModelContext`. `@Query` is used only where a view genuinely needs live
/// SwiftData observation, and every such call site gets listed in the chunk
/// that introduces it.

// MARK: - Articles

nonisolated protocol ArticleStore: Sendable {

    /// Pane 2's fetch.
    func articles(matching query: ArticleQuery) async throws -> [ArticleSnapshot]

    func article(id: String) async throws -> ArticleSnapshot?

    /// Writes article bodies in. The only ingest path — read state on an
    /// article already cached is left alone, because the server's view of read
    /// state arrives through `setRead` during reconciliation, not through a
    /// content fetch that may predate a local tap.
    func upsert(_ items: [ItemDTO]) async throws

    func setRead(_ id: String, _ isRead: Bool) async throws
    func setRead(_ ids: [String], _ isRead: Bool) async throws

    /// Which of `ids` are already cached. The additive half of Chunk 3's diff:
    /// bodies are fetched only for the ids this doesn't return.
    func existingIDs(among ids: [String]) async throws -> Set<String>

    /// Every locally-unread article id. The subtractive half of the diff — an
    /// id in here but absent from the server's unread set has been read
    /// elsewhere.
    func unreadIDs() async throws -> Set<String>

    /// Per-feed, per-category and total unread, derived from `Article`.
    func unreadCounts() async throws -> UnreadCounts

    /// Deletes read articles crawled before `date`. Unread articles are never
    /// pruned, at any age.
    ///
    /// The boundary is `crawledAt`, never `publishedAt` — a feed backfilling
    /// old posts would otherwise be pruned on first sync, and a feed dating its
    /// posts into the future would never be pruned at all.
    func prune(readBefore date: Date) async throws
}

// MARK: - Feeds and categories

nonisolated protocol FeedStore: Sendable {

    func categories() async throws -> [CategorySnapshot]
    func feeds() async throws -> [FeedSnapshot]
    func feeds(inCategory categoryID: String) async throws -> [FeedSnapshot]

    /// Makes the local category list match `tag/list`.
    ///
    /// Replace rather than merge: the server owns the feed tree, so a folder
    /// deleted there has to disappear here too. Local-only state — a category's
    /// collapsed flag — is carried across.
    func replaceCategories(from tags: [TagDTO]) async throws

    /// Makes the local feed list match `subscription/list`, carrying across the
    /// downloaded favicon. Articles belonging to a feed that's gone are deleted
    /// with it, so the cache can't accumulate rows nothing can reach.
    func replaceFeeds(from subscriptions: [SubscriptionDTO]) async throws

    /// Pane 1's disclosure state.
    func setCollapsed(_ isCollapsed: Bool, categoryID: String) async throws

    /// Caches a downloaded favicon.
    func setIconData(_ data: Data?, feedID: String) async throws
}
