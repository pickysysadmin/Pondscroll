//
//  SyncEngine.swift
//  Pondscroll
//

import Foundation

/// What one `sync()` did.
nonisolated struct SyncReport: Sendable, Equatable {
    /// Queued operations the server accepted.
    var pushedOperations = 0
    /// Operations still queued afterwards. Non-zero means a push failed.
    var pendingOperations = 0
    /// Why the push stopped, if it did. The pull ran regardless.
    var pushFailure: String?

    /// Unread ids the server returned.
    var serverUnreadCount = 0
    /// True when the ids pull hit its ceiling. The list is then the newest
    /// `maxUnreadIDs` rather than the whole unread set, and read-by-absence is
    /// suppressed for the sync — see `reconcile`.
    var isTruncated = false
    /// Unread ids the server sent that this client couldn't parse. Non-zero
    /// means an interop mismatch: those articles never arrive, and enough of
    /// them cuts the pull short.
    var discardedIDs = 0

    /// Article bodies fetched and written, the read backfill included.
    var fetchedArticles = 0
    /// The share of `fetchedArticles` the read backfill accounted for.
    var backfilledArticles = 0
    /// Why the read backfill stopped, if it did. The sync succeeded regardless —
    /// it fills a convenience view and nothing depends on it.
    var backfillFailure: String?
    /// Articles the server said were read that this device still had unread.
    var markedRead = 0
    /// Articles the server said were unread that this device had read.
    var markedUnread = 0

    var didPushFail: Bool { pushFailure != nil }
}

/// Pushes local changes, then makes the local cache match the server.
///
/// **`docs/references/02-PondscrollSyncBehaviour.md` is the reference for this
/// file** — the full request sequence, the rules that cause silent data loss if
/// broken, the FreshRSS behaviour measured where the third-party guidance is
/// wrong or silent, and where Pondscroll diverges from it on purpose.
///
/// **Id-diff, never `ot`.** Every sync pulls the full list of unread item ids
/// and treats it as the authoritative unread set; bodies are fetched only for
/// ids the store doesn't already have. An `ot`-bounded pull looks cheaper and is
/// wrong — it never sees a newly subscribed feed's back catalogue, an article
/// re-marked unread at any age, or an article a server-side filter moved back
/// into the unread set. This is settled; see the implementation plan.
actor SyncEngine {

    /// Ids per `stream/items/contents` round trip. The client batches at the
    /// same size internally; the engine batches too so that memory stays bounded
    /// on a first sync of tens of thousands of articles, and so a failure
    /// halfway through leaves the batches before it already saved.
    static let contentBatchSize = 100

    private let api: any GReaderAPI
    private let articles: any ArticleStore
    private let feeds: any FeedStore
    private let queue: PendingOperationQueue
    private let pruner: CachePruner?
    private let maxUnreadIDs: Int
    private let maxReadBackfillIDs: Int
    private let pageSize: Int

    init(
        api: any GReaderAPI,
        articles: any ArticleStore,
        feeds: any FeedStore,
        queue: PendingOperationQueue,
        pruner: CachePruner? = nil,
        maxUnreadIDs: Int = GReaderClient.maxUnreadIDs,
        maxReadBackfillIDs: Int = GReaderClient.maxReadBackfillIDs,
        pageSize: Int = GReaderClient.defaultPageSize
    ) {
        self.api = api
        self.articles = articles
        self.feeds = feeds
        self.queue = queue
        self.pruner = pruner
        self.maxUnreadIDs = maxUnreadIDs
        self.maxReadBackfillIDs = maxReadBackfillIDs
        self.pageSize = pageSize
    }

    /// One full synchronisation.
    ///
    /// Push runs first and its failures are reported rather than thrown. Pull
    /// failures throw: a half-applied pull is the caller's problem to surface,
    /// and everything written before the failure is already committed.
    @discardableResult
    func sync(now: Date = .now) async throws -> SyncReport {
        var report = SyncReport()

        // Push before pull. FreshRSS is the source of truth and the pull
        // overwrites local read state, so an unpushed local change would be
        // silently discarded if the order were reversed.
        let push = await queue.drain(pushingTo: api)
        report.pushedOperations = push.pushed
        report.pendingOperations = push.remaining
        report.pushFailure = push.failure

        // Checked between the *pull* stages, not only at the network awaits.
        // Each one commits to the store, so a sync cancelled mid-way — by a
        // sign-out, which is about to delete everything — has to stop before the
        // next write rather than merely before the next request.
        //
        // The push above is deliberately outside that, and this is the only
        // place saying so: draining the queue sends changes the *user* made, and
        // a sign-out is the last chance the app has to get them to the server
        // they belong to. Cancelling it would discard them silently, which is a
        // worse outcome than one extra round trip to an account being removed.
        try Task.checkCancellation()
        try await pullFeedTree()
        try Task.checkCancellation()
        let pull = try await pullUnreadIDs(into: &report)
        try Task.checkCancellation()
        try await fetchMissingBodies(for: pull.ids, into: &report)
        try Task.checkCancellation()
        try await reconcile(serverUnread: pull, into: &report)

        // Between reconcile and prune, and both halves of that matter.
        //
        // After reconcile, because reconcile is what marks read-by-absence, and
        // it would stamp `readAt = .now` on ids it saw as newly read. Backfilled
        // articles arrive already read and carrying their crawl date, so letting
        // them land afterwards leaves that date intact — `setRead` skips a row
        // whose state already matches.
        //
        // Before prune, so a backfill that has drifted outside the window is
        // cleared in the same sync rather than sitting there until the next one.
        try Task.checkCancellation()
        try await backfillReadArticles(now: now, into: &report)

        try Task.checkCancellation()
        try await pruner?.prune(now: now)

        return report
    }

    // MARK: - Pull

    /// `tag/list` then `subscription/list`, in that order.
    ///
    /// Both are replace-not-merge — the server owns the tree, so a folder or
    /// subscription deleted there disappears here, and an unsubscribed feed
    /// takes its articles with it. That's what makes the order load-bearing:
    /// run them the other way round and every feed briefly points at a
    /// `categoryID` that no longer exists.
    ///
    /// The one thing they don't replace with is *nothing* — see the guard below.
    private func pullFeedTree() async throws {
        let tags = try await api.tags()
        let subscriptions = try await api.subscriptions()

        // `replaceFeeds` refuses an empty list outright — see there for why. It
        // has to be the whole tree or none of it: applying the tags alone would
        // delete every folder and leave the surviving feeds pointing at
        // `categoryID`s that nothing refreshes, and the sidebar files a feed
        // under its category or nowhere. Those feeds would vanish from Pane 1
        // while still sitting in the store.
        guard !subscriptions.isEmpty else { return }

        try await feeds.replaceCategories(from: tags)
        try await feeds.replaceFeeds(from: subscriptions)
    }

    /// The authoritative unread set.
    ///
    /// `unread-count` is deliberately not consulted, here or anywhere: one
    /// article read and one arriving leaves the total unchanged, so using it to
    /// skip the pull loses both changes.
    private func pullUnreadIDs(into report: inout SyncReport) async throws -> ItemIDList {
        let pull = try await api.allItemIDs(
            in: .readingList,
            excluding: .read,
            pageSize: pageSize,
            maximum: maxUnreadIDs,
            // No `ot` here, ever. See the note on `GReaderClient.itemIDs`.
            newerThan: nil
        )
        report.serverUnreadCount = pull.ids.count
        report.isTruncated = pull.isTruncated
        report.discardedIDs = pull.discardedIDs
        return pull
    }

    /// Bodies for the ids the store doesn't have — the additive half of the diff.
    private func fetchMissingBodies(for serverIDs: [String], into report: inout SyncReport) async throws {
        let cached = try await articles.existingIDs(among: serverIDs)
        let missing = serverIDs.filter { !cached.contains($0) }

        for start in stride(from: 0, to: missing.count, by: Self.contentBatchSize) {
            let batch = Array(missing[start..<min(start + Self.contentBatchSize, missing.count)])
            let items = try await api.contents(ids: batch)
            // Sanitized here, across cores, so the store only copies strings in.
            // Inside the store this was ~90 % of the upsert, run serially while
            // every other read waited.
            try await articles.upsert(await PreparedItem.prepare(items))
            report.fetchedArticles += items.count
        }
    }

    /// Fills the `all` view with read articles the user never saw arrive.
    ///
    /// Pondscroll only ever pulls *unread* ids, so without this an article is
    /// part of the local read history solely because it passed through this
    /// device unread first. Nothing read before the install, and nothing read
    /// then pruned, would ever appear.
    ///
    /// **The retention policy is the depth**, taken from the pruner rather than
    /// held here — see `CachePruner.currentPolicy` for why it can't be a second
    /// setting. With no pruner there is no policy and so no backfill.
    ///
    /// This is the one place in Pondscroll that passes `ot`, and it is the use
    /// the sync guidance endorses: what a bounded read pull misses is a gap in a
    /// convenience view, never an unread article. `always` sends no `ot` at all
    /// and is bounded only by `maxReadBackfillIDs`.
    ///
    /// Failures are swallowed on purpose. A server that rejects `ot`, or is slow
    /// enough to time out on a pull this size, must not take the sync down with
    /// it — everything correctness depends on has already been committed by the
    /// time this runs.
    private func backfillReadArticles(now: Date, into report: inout SyncReport) async throws {
        guard let pruner, case let policy = await pruner.currentPolicy, policy != .never else { return }

        do {
            let pull = try await api.allItemIDs(
                // The read stream itself, not `reading-list` unfiltered. There is
                // no `xt` for "exclude unread", so the unfiltered form lists every
                // unread id too — and with `r=n` those are the newest, so they
                // fill the budget first. An account with more unread articles than
                // `maxReadBackfillIDs` would back-fill *nothing*, and the bigger
                // the backlog the more completely it would fail. Verified against
                // the dev instance: `s=…/state/com.google/read` returns exactly
                // the read items and honours `ot`.
                in: .read,
                excluding: nil,
                pageSize: pageSize,
                maximum: maxReadBackfillIDs,
                newerThan: policy.cutoff(from: now)
            )
            let before = report.fetchedArticles
            try await fetchMissingBodies(for: pull.ids, into: &report)
            report.backfilledArticles = report.fetchedArticles - before
        } catch {
            report.backfillFailure = String(describing: error)
        }
    }

    /// Makes local read state match the server's.
    ///
    /// `upsert` will not do this — it deliberately leaves read state alone on an
    /// article already cached, because a content fetch can carry a server view
    /// that predates a local tap. Read state moves through `setRead` only, and
    /// this is where it's called.
    private func reconcile(serverUnread pull: ItemIDList, into report: inout SyncReport) async throws {
        let serverIDs = Set(pull.ids)

        // Articles carrying a queued operation are left out of both halves. Push
        // ran first, so anything still in the queue is a push that *failed*, and
        // the server's answer therefore predates the user's change. Acting on it
        // would revert them.
        let pending = try await queue.pending()
        let excluded = Set(
            pending.compactMap { operation -> String? in
                switch operation.kind {
                case .markRead, .markUnread: operation.targetID
                case .markAllRead: nil
                }
            }
        )

        // A queued `markAllRead` names no ids, so it cannot be excluded article
        // by article the way the two above are — and mapping it to nil left it
        // protecting nothing at all, which is the opposite of what the comment
        // directly above claims. The user taps Mark All Read, the push 503s, and
        // the same sync's mark-unread half restores every article they just
        // cleared. It reconverges once the push lands, so this is UI thrash
        // rather than data loss, but it is thrash on the one action whose whole
        // point is that the list goes empty.
        //
        // Skipping the mark-unread half covers it exactly. That half only ever
        // acts on articles that are read locally and unread on the server —
        // which is precisely the set a pending `markAllRead` just created — so
        // with one queued there is no way to tell "read here by that tap" from
        // "marked unread on another device", and the tap is the more recent
        // fact. The cost is that a genuine cross-device unread waits for the
        // next sync after the push succeeds: the same one-sync delay the per-id
        // exclusion above already imposes, and the queue drains on every sync.
        let hasQueuedMarkAllRead = pending.contains { $0.kind == .markAllRead }

        let localUnread = try await articles.unreadIDs()

        // Present in the server's unread set but read here: marked unread on
        // another device. Without this the article never comes back — it's
        // already cached, so no body fetch touches it, and `upsert` wouldn't
        // change its read state if it did.
        let cached = try await articles.existingIDs(among: pull.ids)
        let toMarkUnread: Set<String> = hasQueuedMarkAllRead
            ? []
            : cached.subtracting(localUnread).subtracting(excluded)
        if !toMarkUnread.isEmpty {
            try await articles.setRead(Array(toMarkUnread), false)
            report.markedUnread = toMarkUnread.count
        }

        // Absent from the server's unread set but unread here: read elsewhere.
        // Without this, marking an article read on another device never reaches
        // Pondscroll and Pane 1's counts drift upward forever.
        //
        // Only sound when the list is complete. A truncated pull is missing the
        // *oldest* unread ids — `r=n` guarantees that much — and treating their
        // absence as "read" would silently mark read everything past the
        // ceiling. Skip the pass instead; the next sync with a smaller unread
        // set picks it up.
        guard !pull.isTruncated else { return }

        // Uncapped on purpose. A user asking for the same transition gets a
        // destructive-role dialog naming the count; a sync gets no prompt,
        // because a sync is not a command — it is the definition of syncing a
        // read state, and reading is what the other device already did. A
        // proportional cap would interrogate someone who cleared 200 articles
        // on their phone. The count is reported instead: `report.markedRead`
        // reaches the sidebar through `SyncState.afterSuccessfulPull`.
        let toMarkRead = localUnread.subtracting(serverIDs).subtracting(excluded)
        if !toMarkRead.isEmpty {
            try await articles.setRead(Array(toMarkRead), true)
            report.markedRead = toMarkRead.count
        }
    }
}
