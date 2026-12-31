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

    /// The same query as `rows(matching:)`, with the article bodies.
    ///
    /// Nothing in the app fetches lists of whole articles — Pane 2 takes rows
    /// and Pane 3 takes one article by id. This is the general form, and what
    /// the store's own tests assert against.
    func articles(matching query: ArticleQuery) async throws -> [ArticleSnapshot]

    /// Pane 2's fetch: the same query, without the bodies. See `ArticleRow`.
    func rows(matching query: ArticleQuery) async throws -> [ArticleRow]

    func article(id: String) async throws -> ArticleSnapshot?

    /// Writes article bodies in. The only ingest path — read state on an
    /// article already cached is left alone, because the server's view of read
    /// state arrives through `setRead` during reconciliation, not through a
    /// content fetch that may predate a local tap.
    ///
    /// Takes `PreparedItem`s so the body arrives already sanitized, and so the
    /// filtering happens before the store rather than inside it. See there.
    func upsert(_ items: [PreparedItem]) async throws

    func setRead(_ id: String, _ isRead: Bool) async throws
    func setRead(_ ids: [String], _ isRead: Bool) async throws

    /// Caches a full-text extraction against an article, or clears it with nil.
    ///
    /// Separate from `upsert` because it isn't ingest: the value doesn't come
    /// from the server and must survive a re-fetch that does. `Article.apply`
    /// leaves `extractedHTML` alone for exactly that reason, so a re-synced
    /// article keeps the work already spent extracting it.
    func setExtractedHTML(_ html: String?, id: String) async throws

    /// Caches an Apple Intelligence summary against an article, or clears it
    /// with nil.
    ///
    /// Same shape and same reasoning as `setExtractedHTML` above: not ingest,
    /// so not part of `upsert`, and `Article.apply` leaves `aiSummary` alone so
    /// a re-synced article keeps a summary the model already spent time
    /// generating.
    ///
    /// `engine` is which model wrote it, because the summary sheet says whether
    /// the article left the device (#76). Ignored when clearing.
    func setAISummary(_ summary: String?, by engine: SummaryEngine, id: String) async throws

    /// Records how far through the body the reader had scrolled, 0…1, or clears
    /// it with nil.
    ///
    /// Same shape and same reasoning again: not ingest, so not part of `upsert`,
    /// and `Article.apply` leaves it alone. Written once per reading rather than
    /// once per frame — see `ArticleReaderModel.flushScrollProgress()`, which is
    /// the only caller.
    func setReadingProgress(_ progress: Double?, id: String) async throws

    /// Which of `ids` are already cached. The additive half of Chunk 3's diff:
    /// bodies are fetched only for the ids this doesn't return.
    func existingIDs(among ids: [String]) async throws -> Set<String>

    /// Locally-unread article ids within a scope. The subtractive half of the
    /// diff — an id in here but absent from the server's unread set has been
    /// read elsewhere.
    func unreadIDs(inScope scope: ArticleQuery.Scope) async throws -> Set<String>

    /// How many articles in a scope are unread. `unreadIDs(inScope:)` counted
    /// without building the set — Pane 2's header reads this on every load.
    func unreadCount(inScope scope: ArticleQuery.Scope) async throws -> Int

    /// The newest `crawledAt` among the scope's unread articles, or nil when it
    /// has none.
    ///
    /// This is the cutoff `mark-all-as-read` sends. Unread only, because those
    /// are the only articles the mutation changes, and `crawledAt` because it's
    /// the timestamp the server's `ts` parameter is measured against.
    func newestCrawledAt(inScope scope: ArticleQuery.Scope) async throws -> Date?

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

extension ArticleStore {
    /// Every locally-unread article id, across all feeds.
    func unreadIDs() async throws -> Set<String> {
        try await unreadIDs(inScope: .all)
    }

    /// Prepares `items` and writes them in. For callers that have no batch
    /// worth parallelizing on their own: the UI-test fixture, and tests.
    func upsert(_ items: [ItemDTO]) async throws {
        try await upsert(await PreparedItem.prepare(items))
    }
}

// MARK: - Pending operations

/// The queue's half of the seam.
///
/// Chunk 2 built the `@Model` and its snapshot but no protocol, because the
/// queue that drains it is Chunk 3's.
nonisolated protocol PendingOperationStore: Sendable {

    /// Queued operations in the order they were made. A row whose stored `kind`
    /// this build doesn't recognise is skipped rather than crashing the drain.
    func pendingOperations() async throws -> [PendingOperationSnapshot]

    /// Adds an operation, replacing any existing one for the same `targetID`.
    ///
    /// Replacing rather than appending is what keeps a user tapping read /
    /// unread / read from queueing three round trips for one article — the last
    /// tap is the only one the server needs to hear about. `markAllRead` has no
    /// target and is never coalesced: each carries its own scope and cutoff.
    func enqueue(_ operation: PendingOperationSnapshot) async throws

    /// Drops operations the server has confirmed.
    func removeOperations(_ ids: [UUID]) async throws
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
    ///
    /// An **empty** list is refused rather than applied: it would name no feed
    /// and so delete every one of them, articles included, on the word of a
    /// server that is likelier to be failing than to be reporting an empty
    /// account.
    func replaceFeeds(from subscriptions: [SubscriptionDTO]) async throws

    /// Pane 1's disclosure state.
    func setCollapsed(_ isCollapsed: Bool, categoryID: String) async throws

    /// Caches a downloaded favicon.
    func setIconData(_ data: Data?, feedID: String) async throws
}
