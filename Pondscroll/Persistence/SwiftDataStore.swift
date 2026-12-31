//
//  SwiftDataStore.swift
//  Pondscroll
//

import Foundation
import SwiftData

/// The SwiftData implementation of both store protocols.
///
/// An actor so every fetch and mutation happens off the main actor on a
/// context it owns exclusively — sync writes thousands of rows and must not
/// stall Pane 2's scrolling. Callers get value-type snapshots back; no
/// `ModelContext` and no `@Model` instance ever crosses this boundary.
///
/// Deliberately not `@ModelActor` (#94). That macro's executor,
/// `DefaultSerialModelExecutor`, runs every job on the main thread, wherever
/// the actor is built and with or without default `MainActor` isolation
/// (measured on the iOS 27.0 simulator and macOS 27.0). A plain actor runs on
/// the cooperative pool, and its serial isolation gives the context the
/// one-at-a-time access it needs. `StoreThreadingTests` pins this.
///
/// One actor implements both protocols because feeds, categories and articles
/// share a container, and queries like `unreadCounts()` and a category-scoped
/// article fetch have to join across them in a single context.
actor SwiftDataStore: ArticleStore, FeedStore, PendingOperationStore {

    nonisolated let modelContainer: ModelContainer

    /// Built on first use, inside the actor's isolation, not in `init` (#122).
    ///
    /// A synchronous actor `init` runs on its caller's thread, and the store is
    /// built by `AppEnvironment` on the main actor. A context made there binds
    /// to the main queue, and its first use on the cooperative pool makes
    /// SwiftData log "Unbinding from the main queue". Created lazily, it is
    /// made on the thread that will use it.
    private(set) lazy var modelContext: ModelContext = {
        contextWasCreatedOnMainThread = Thread.isMainThread
        return ModelContext(modelContainer)
    }()

    /// Where `modelContext` was built: nil until first use.
    /// `StoreThreadingTests` reads it.
    private(set) var contextWasCreatedOnMainThread: Bool?

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    /// Ceiling on ids per `IN`-style predicate. A sync can hand over tens of
    /// thousands of ids at once, and one predicate that wide is slower than
    /// several narrow ones — and on some SQLite builds, refused outright.
    private static let fetchBatchSize = 500

    // MARK: - Articles

    func articles(matching query: ArticleQuery) throws -> [ArticleSnapshot] {
        try matches(query).map(\.snapshot)
    }

    func rows(matching query: ArticleQuery) throws -> [ArticleRow] {
        // Only the columns a row draws, so a 500-row list doesn't carry 3 MB of
        // article bodies to Pane 2 — see `ArticleRow`. Dropped when a search is
        // running, because that reads the body to match against it.
        let properties: [PartialKeyPath<Article>]? = query.normalizedSearchText == nil
            ? [\.id, \.feedID, \.title, \.publishedAt, \.isRead]
            : nil
        return try matches(query, fetching: properties).map(\.row)
    }

    /// The one fetch behind both of the above.
    ///
    /// `fetching` is SwiftData's `propertiesToFetch`: nil for every column.
    private func matches(
        _ query: ArticleQuery,
        fetching properties: [PartialKeyPath<Article>]? = nil
    ) throws -> [Article] {
        let (anyFeed, scopeFeedIDs) = try resolve(query.scope)
        let anyReadState = query.readFilter == .all

        var descriptor = FetchDescriptor<Article>(
            predicate: #Predicate<Article> { article in
                (anyFeed || scopeFeedIDs.contains(article.feedID))
                    && (anyReadState || !article.isRead)
            },
            sortBy: [
                SortDescriptor(
                    \Article.publishedAt,
                    order: query.sort == .newestFirst ? .reverse : .forward
                )
            ]
        )

        if let properties {
            descriptor.propertiesToFetch = properties
        }

        guard let search = query.normalizedSearchText else {
            // The limit can only be pushed into the fetch when nothing filters
            // afterwards; otherwise it would cap the candidates, not the results.
            if let limit = query.limit { descriptor.fetchLimit = limit }
            return try modelContext.fetch(descriptor)
        }

        // Filtered in memory rather than in the predicate: SwiftData's
        // predicate support for case- and diacritic-insensitive string
        // matching is uneven across releases, and body text has no index that a
        // predicate could use anyway.
        //
        // A page at a time (#135), because a search reads whole bodies and the
        // server decides how many there are. It stops once there are enough
        // results. The id settles ties, so no page repeats or skips a row.
        descriptor.sortBy.append(SortDescriptor(\.id))
        descriptor.fetchLimit = Self.fetchBatchSize
        var results: [Article] = []
        var offset = 0
        while true {
            descriptor.fetchOffset = offset
            let page = try modelContext.fetch(descriptor)
            results += page.filter {
                $0.title.localizedStandardContains(search)
                    || $0.contentHTML.localizedStandardContains(search)
            }
            if let limit = query.limit, results.count >= limit {
                return Array(results.prefix(limit))
            }
            guard page.count == Self.fetchBatchSize else { return results }
            offset += page.count
        }
    }

    func article(id: String) throws -> ArticleSnapshot? {
        guard let canonical = ItemIdentifier.canonical(id) else { return nil }
        var descriptor = FetchDescriptor<Article>(
            predicate: #Predicate { $0.id == canonical }
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.snapshot
    }

    func upsert(_ items: [PreparedItem]) throws {
        // Ids are normalized up front: a row keyed on the decimal form
        // `stream/items/ids` returns would look new on every single sync.
        let incoming = items.compactMap { item -> (String, PreparedItem)? in
            guard let id = ItemIdentifier.canonical(item.dto.id) else { return nil }
            return (id, item)
        }
        guard !incoming.isEmpty else { return }

        var known = try articles(withIDs: incoming.map(\.0))

        for (id, item) in incoming {
            if let article = known[id] {
                article.apply(item)
            } else if let article = Article(item) {
                modelContext.insert(article)
                // Registered immediately so a payload repeating the same id
                // updates the row it just inserted instead of inserting twice.
                known[id] = article
            }
        }

        try modelContext.save()
    }

    func setRead(_ id: String, _ isRead: Bool) throws {
        try setRead([id], isRead)
    }

    func setRead(_ ids: [String], _ isRead: Bool) throws {
        let canonical = ids.compactMap(ItemIdentifier.canonical)
        guard !canonical.isEmpty else { return }

        let now = Date.now
        for article in try articles(withIDs: canonical).values where article.isRead != isRead {
            article.isRead = isRead
            // Only on a real transition, so re-marking a read article read
            // doesn't reset when it was first read.
            article.readAt = isRead ? now : nil
        }

        try modelContext.save()
    }

    func setExtractedHTML(_ html: String?, id: String) throws {
        guard let canonical = ItemIdentifier.canonical(id),
              let article = try articles(withIDs: [canonical])[canonical] else { return }
        article.extractedHTML = html
        try modelContext.save()
    }

    func setAISummary(
        _ summary: String?,
        by engine: SummaryEngine = .onDevice,
        id: String
    ) throws {
        guard let canonical = ItemIdentifier.canonical(id),
              let article = try articles(withIDs: [canonical])[canonical] else { return }
        article.aiSummary = summary
        article.aiSummaryEngine = summary == nil ? nil : engine.rawValue
        try modelContext.save()
    }

    func setReadingProgress(_ progress: Double?, id: String) throws {
        guard let canonical = ItemIdentifier.canonical(id),
              let article = try articles(withIDs: [canonical])[canonical] else { return }
        // Clamped here as well as in the reader, because this is the value a
        // later launch scrolls to and there is no second chance to sanitise it:
        // a fraction outside 0…1 stored once would send every reopen of that
        // article to the wrong place.
        article.readingProgress = progress.map { min(1, max(0, $0)) }
        try modelContext.save()
    }

    func existingIDs(among ids: [String]) throws -> Set<String> {
        let canonical = ids.compactMap(ItemIdentifier.canonical)
        guard !canonical.isEmpty else { return [] }
        return Set(try articles(withIDs: canonical).keys)
    }

    func unreadIDs(inScope scope: ArticleQuery.Scope) throws -> Set<String> {
        let (anyFeed, scopeFeedIDs) = try resolve(scope)
        // In pages (#135): unread articles are never pruned, so the server
        // decides how many there are. Bodies are the bulk of an article row and
        // nothing here reads them.
        var ids: Set<String> = []
        try modelContext.forEachPage(
            matching: #Predicate<Article> { article in
                (anyFeed || scopeFeedIDs.contains(article.feedID)) && !article.isRead
            },
            fetching: [\.id]
        ) { page in
            for article in page { ids.insert(article.id) }
        }
        return ids
    }

    func unreadCount(inScope scope: ArticleQuery.Scope) throws -> Int {
        let (anyFeed, scopeFeedIDs) = try resolve(scope)
        return try modelContext.fetchCount(FetchDescriptor<Article>(
            predicate: #Predicate<Article> { article in
                (anyFeed || scopeFeedIDs.contains(article.feedID)) && !article.isRead
            }
        ))
    }

    func newestCrawledAt(inScope scope: ArticleQuery.Scope) throws -> Date? {
        let (anyFeed, scopeFeedIDs) = try resolve(scope)
        var descriptor = FetchDescriptor<Article>(
            predicate: #Predicate<Article> { article in
                (anyFeed || scopeFeedIDs.contains(article.feedID)) && !article.isRead
            },
            sortBy: [SortDescriptor(\Article.crawledAt, order: .reverse)]
        )
        // The whole scope reduced to one row — the alternative is fetching every
        // article in it and taking a maximum in the caller.
        descriptor.fetchLimit = 1
        descriptor.propertiesToFetch = [\.crawledAt]
        return try modelContext.fetch(descriptor).first?.crawledAt
    }

    func unreadCounts() throws -> UnreadCounts {
        // One count per feed rather than one fetch of every unread row (#89):
        // this runs after every open, toggle and sync, and the old cost grew
        // with the unread backlog. Feeds carry their icons, so fetch only the
        // two columns the roll-up reads.
        // fetch-rule: no more feeds than one subscription list held, since `replaceFeeds` deletes the rest.
        var feedDescriptor = FetchDescriptor<Feed>()
        feedDescriptor.propertiesToFetch = [\.id, \.categoryID]
        let feeds = try modelContext.fetch(feedDescriptor)

        var byFeed: [String: Int] = [:]
        var byCategory: [String: Int] = [:]
        for feed in feeds {
            let feedID = feed.id
            let count = try modelContext.fetchCount(FetchDescriptor<Article>(
                predicate: #Predicate { !$0.isRead && $0.feedID == feedID }
            ))
            // Absent rather than zero, as the per-row tally always left them.
            guard count > 0 else { continue }
            byFeed[feedID] = count
            if let categoryID = feed.categoryID {
                byCategory[categoryID, default: 0] += count
            }
        }

        // The total is its own count so that unread articles whose feed has no
        // row still reach it. `replaceFeeds` deletes those, so the shortfall is
        // normally zero and the fallback below never runs.
        let total = try modelContext.fetchCount(
            FetchDescriptor<Article>(predicate: #Predicate { !$0.isRead })
        )
        if byFeed.values.reduce(0, +) < total {
            let known = feeds.map(\.id)
            // In pages (#135): the server names each article's feed, so it could
            // send any number that belong to none.
            try modelContext.forEachPage(
                matching: #Predicate<Article> { !$0.isRead && !known.contains($0.feedID) },
                fetching: [\.feedID]
            ) { page in
                for article in page { byFeed[article.feedID, default: 0] += 1 }
            }
        }

        return UnreadCounts(byFeed: byFeed, byCategory: byCategory, total: total)
    }

    func prune(readBefore date: Date) throws {
        // `readAt`, not `crawledAt`. "Keep read items for a week" means a week
        // from the read, and a feed handing over week-old posts is the normal
        // case — measuring the crawl deleted them the sync after they were read,
        // whatever the setting said. `publishedAt` stays wrong for the reason it
        // always was: the feed controls it, and feeds date posts into the future.
        try stampUnreadableReadDates()

        try modelContext.delete(
            model: Article.self,
            where: #Predicate { article in
                if let readAt = article.readAt {
                    article.isRead && readAt < date
                } else {
                    false
                }
            }
        )
        try modelContext.save()
    }

    /// Gives every read article a `readAt`, so the prune above is one comparison.
    ///
    /// `readAt` has been on the model since Chunk 2 and written on every read
    /// transition, but nothing consumed it until retention did, so a store
    /// written by an earlier build holds read rows with no stamp at all. The
    /// crawl date is the same fallback a server-side read import uses — see
    /// `Article.init(_:)` — which is what keeps one clock under both.
    /// **The save is load-bearing.** `delete(model:where:)` is a bulk delete run
    /// against the store, not a pass over the context's objects, so it cannot see
    /// a `readAt` that exists only as an unsaved change. Without this the rows
    /// this method just stamped are still nil to the predicate below, and every
    /// one of them survives a prune it should not have.
    private func stampUnreadableReadDates() throws {
        // Each page is saved as it's done (#135).
        try modelContext.forEachPage(
            matching: #Predicate<Article> { $0.isRead && $0.readAt == nil }
        ) { page in
            for article in page { article.readAt = article.crawledAt }
        }
    }

    // MARK: - Whole-cache deletion

    /// Deletes every cached row: articles, feeds, categories and anything still
    /// queued to send.
    ///
    /// Removing or changing the account calls this. Article and feed ids are the
    /// server's own, so a second account's first sync would otherwise fold into
    /// the first one's cache — same id space, different server, and no way to
    /// tell one account's `feed/2` from another's after the fact.
    ///
    /// Deliberately not `prune`: retention keeps unread articles at any age, and
    /// the whole point here is that nothing survives.
    func deleteEverything() throws {
        // Articles before feeds: `Feed` is what article rows are keyed against,
        // and deleting the parent first would leave the pass over articles
        // walking rows a cascade may already have taken.
        try modelContext.delete(model: Article.self)
        try modelContext.delete(model: PendingOperation.self)
        try modelContext.delete(model: Feed.self)
        try modelContext.delete(model: FeedCategory.self)
        try modelContext.save()
    }

    // MARK: - Pending operations

    func pendingOperations() throws -> [PendingOperationSnapshot] {
        // fetch-rule: one row for each article the reader changed and each Mark All Read. No server adds any.
        let descriptor = FetchDescriptor<PendingOperation>(
            sortBy: [SortDescriptor(\PendingOperation.createdAt)]
        )
        // `compactMap`, not `map`: a row written by a newer build with a `kind`
        // this one doesn't know is skipped rather than crashing the drain.
        return try modelContext.fetch(descriptor).compactMap(\.snapshot)
    }

    func enqueue(_ operation: PendingOperationSnapshot) throws {
        if let targetID = operation.targetID {
            // Last tap wins. Without this, toggling one article back and forth
            // queues a round trip per tap and the queue grows without bound.
            let target: String? = targetID
            try modelContext.delete(
                model: PendingOperation.self,
                where: #Predicate { $0.targetID == target }
            )
        }

        modelContext.insert(
            PendingOperation(
                id: operation.id,
                kind: operation.kind,
                targetID: operation.targetID,
                streamID: operation.streamID,
                beforeTimestamp: operation.beforeTimestamp,
                createdAt: operation.createdAt
            )
        )
        try modelContext.save()
    }

    func removeOperations(_ ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        for start in stride(from: 0, to: ids.count, by: Self.fetchBatchSize) {
            let batch = Array(ids[start..<min(start + Self.fetchBatchSize, ids.count)])
            try modelContext.delete(
                model: PendingOperation.self,
                where: #Predicate { batch.contains($0.id) }
            )
        }
        try modelContext.save()
    }

    // MARK: - Feeds and categories

    func categories() throws -> [CategorySnapshot] {
        // fetch-rule: no more folders than one tag list held, since `replaceCategories` deletes the rest.
        let descriptor = FetchDescriptor<FeedCategory>(
            sortBy: [SortDescriptor(\FeedCategory.sortIndex)]
        )
        return try modelContext.fetch(descriptor).map(\.snapshot)
    }

    func feeds() throws -> [FeedSnapshot] {
        // fetch-rule: no more feeds than one subscription list held, since `replaceFeeds` deletes the rest.
        let descriptor = FetchDescriptor<Feed>(sortBy: [SortDescriptor(\Feed.sortIndex)])
        return try modelContext.fetch(descriptor).map(\.snapshot)
    }

    func feeds(inCategory categoryID: String) throws -> [FeedSnapshot] {
        let target: String? = categoryID
        // fetch-rule: no more feeds than one subscription list held, since `replaceFeeds` deletes the rest.
        let descriptor = FetchDescriptor<Feed>(
            predicate: #Predicate { $0.categoryID == target },
            sortBy: [SortDescriptor(\Feed.sortIndex)]
        )
        return try modelContext.fetch(descriptor).map(\.snapshot)
    }

    func replaceCategories(from tags: [TagDTO]) throws {
        // `isFolder`, not `isCategory`: FreshRSS returns per-article user tags
        // under the same `user/-/label/…` shape, and those are not sidebar rows.
        let folders = tags.filter(\.isFolder)

        var known = Dictionary(
            // fetch-rule: no more folders than one tag list held, since `replaceCategories` deletes the rest.
            try modelContext.fetch(FetchDescriptor<FeedCategory>()).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen: Set<String> = []

        for (index, dto) in folders.enumerated() {
            seen.insert(dto.id)
            if let category = known[dto.id] {
                category.apply(dto, sortIndex: index)
            } else if let category = FeedCategory(dto, sortIndex: index) {
                modelContext.insert(category)
                known[dto.id] = category
            }
        }

        // A folder deleted on the server disappears here too — it's the source
        // of truth for the tree. Feeds that referenced it get a fresh
        // `categoryID` from the `subscription/list` pass that follows.
        for (id, category) in known where !seen.contains(id) {
            modelContext.delete(category)
        }

        try modelContext.save()
    }

    func replaceFeeds(from subscriptions: [SubscriptionDTO]) throws {
        // A server answering `200 {"subscriptions":[]}` is far likelier to be
        // failing than to be reporting a genuinely empty account, and believing
        // it costs the whole cache: every feed here is unnamed by that list, and
        // each deletion cascades to its articles below — bodies, extractions,
        // summaries and reading positions with them. An account that really has
        // no feeds has nothing to reconcile either way, so the only user this
        // costs is one who unsubscribes from their *last* feed: they keep stale
        // rows until they subscribe again, and the next non-empty list clears
        // them. NetNewsWire guards its equivalent the same way, for the same
        // reason.
        //
        // A *partially* truncated list still gets through. Refusing that needs a
        // confirmation Pondscroll has nowhere to put, and refusing it silently
        // would strand a real unsubscribe forever.
        guard !subscriptions.isEmpty else { return }

        var known = Dictionary(
            // fetch-rule: no more feeds than one subscription list held, since `replaceFeeds` deletes the rest.
            try modelContext.fetch(FetchDescriptor<Feed>()).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen: Set<String> = []

        for (index, dto) in subscriptions.enumerated() {
            seen.insert(dto.id)
            if let feed = known[dto.id] {
                feed.apply(dto, sortIndex: index)
            } else {
                let feed = Feed(dto, sortIndex: index)
                modelContext.insert(feed)
                known[dto.id] = feed
            }
        }

        for (id, feed) in known where !seen.contains(id) {
            // Articles go with the feed. Left behind they'd be unreachable from
            // Pane 1 yet still counted and still occupying the cache.
            try modelContext.delete(model: Article.self, where: #Predicate { $0.feedID == id })
            modelContext.delete(feed)
        }

        try modelContext.save()
    }

    func setCollapsed(_ isCollapsed: Bool, categoryID: String) throws {
        var descriptor = FetchDescriptor<FeedCategory>(
            predicate: #Predicate { $0.id == categoryID }
        )
        descriptor.fetchLimit = 1
        guard let category = try modelContext.fetch(descriptor).first else { return }
        category.isCollapsed = isCollapsed
        try modelContext.save()
    }

    func setIconData(_ data: Data?, feedID: String) throws {
        var descriptor = FetchDescriptor<Feed>(predicate: #Predicate { $0.id == feedID })
        descriptor.fetchLimit = 1
        guard let feed = try modelContext.fetch(descriptor).first else { return }
        feed.iconData = data
        try modelContext.save()
    }

    // MARK: - Helpers

    /// A scope as the two values an article predicate needs.
    ///
    /// `anyFeed` is captured inverted so the predicate only ever negates a key
    /// path, not a captured value — `#Predicate` handles that far better.
    private func resolve(_ scope: ArticleQuery.Scope) throws -> (anyFeed: Bool, feedIDs: [String]) {
        switch scope {
        case .all:
            return (true, [])
        case .feed(let feedID):
            return (false, [feedID])
        case .category(let categoryID):
            // An empty category yields an empty list rather than everything.
            return (false, try feedIDs(inCategory: categoryID))
        }
    }

    private func feedIDs(inCategory categoryID: String) throws -> [String] {
        let target: String? = categoryID
        // fetch-rule: no more feeds than one subscription list held, since `replaceFeeds` deletes the rest.
        var descriptor = FetchDescriptor<Feed>(predicate: #Predicate { $0.categoryID == target })
        descriptor.propertiesToFetch = [\.id]
        return try modelContext.fetch(descriptor).map(\.id)
    }

    /// Articles for the given canonical ids, keyed by id, fetched in batches.
    private func articles(withIDs ids: [String]) throws -> [String: Article] {
        var found: [String: Article] = [:]

        for start in stride(from: 0, to: ids.count, by: Self.fetchBatchSize) {
            let batch = Array(ids[start..<min(start + Self.fetchBatchSize, ids.count)])
            // fetch-rule: at most `fetchBatchSize` rows, one for each id in the batch, since `id` is unique.
            let descriptor = FetchDescriptor<Article>(
                predicate: #Predicate { batch.contains($0.id) }
            )
            for article in try modelContext.fetch(descriptor) {
                found[article.id] = article
            }
        }

        return found
    }
}
