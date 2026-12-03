//
//  ArticleListModel.swift
//  Pondscroll
//

import Foundation

/// What Pane 2 draws, and the only place its read-state changes are made.
///
/// **No `@Query`.** Same reasoning as `SidebarModel`: the list needs a scoped,
/// searched, read-filtered fetch that `ArticleQuery` already expresses, and
/// expressing it as a `@Query` would need a `ModelContext` in the view. Reloads
/// are explicit — after a scope change, a filter change, a search edit, a sync,
/// a read-state change, and on returning to the foreground.
///
/// **Every read-state change here goes through `PendingOperationQueue`.**
/// `ArticleStore.setRead` writes locally without queueing a push, so the next
/// sync's read-by-absence pass would revert it — the store call is the sync
/// engine's alone.
@MainActor
@Observable
final class ArticleListModel {

    /// Ceiling on rows fetched at once. Applied after search, so a match that
    /// sorts late isn't dropped before the filter sees it.
    nonisolated static let fetchLimit = 500

    /// How long the search field has to sit still before it's searched.
    ///
    /// A search loads every body in scope and filters them in memory, ~180 ms
    /// on 2,000 articles, and the store actor can't abandon one it has started.
    /// Loading per keystroke queued a full scan per character, with the reader
    /// and Pane 1's counts waiting behind them (#91).
    nonisolated static let searchDebounce: Duration = .milliseconds(250)

    private let articles: any ArticleStore
    private let queue: PendingOperationQueue
    private let calendar: Calendar
    /// Injected so the midnight boundary is testable without the wall clock.
    private let now: @Sendable () -> Date
    /// `searchDebounce`, injected so a test needn't wait it out.
    private let searchDelay: Duration

    // MARK: Inputs

    private(set) var scope: ArticleQuery.Scope
    /// Seeded from the stored session at init and written by `setReadFilter(_:)`
    /// — someone who was browsing everything rather than only the unread comes
    /// back to the list they left.
    ///
    /// Settable rather than `private(set)` because a test drives it directly;
    /// the view goes through `setReadFilter(_:)`, which is the half that
    /// persists.
    var readFilter: ArticleQuery.ReadFilter = .unread
    /// Live filter over title and body, within the current scope.
    var searchText = ""

    // MARK: Outputs

    private(set) var groups: [ArticleGroup] = []
    /// Rows currently listed. What the header reports while a search is active.
    private(set) var matchCount = 0
    /// Unread in the *scope*, independent of the search field and the read
    /// filter — it's what mark-all-as-read would act on, so it's what the
    /// header and that button read.
    private(set) var scopeUnreadCount = 0
    private(set) var failure: String?
    private(set) var hasLoaded = false

    /// The article the reader was last opened on.
    ///
    /// Sticky read is this id layered over the query result, never a mutation
    /// of stored read state: an article marked read on open stays visible and
    /// highlighted on return, giving a last chance to mark it unread. It clears
    /// when a different article or a different scope is chosen.
    private(set) var stickyArticleID: String?

    /// Guards against an older in-flight load overwriting a newer one. A sync,
    /// a reader pop and a search can all start one, and the store is an actor,
    /// so completion order isn't the order they were started in.
    private var loadToken = 0

    /// The load `searchTextChanged()` has scheduled, still waiting out the
    /// debounce or running. Readable so a test can await it.
    private(set) var pendingSearch: Task<Void, Never>?

    /// Where the read filter is remembered between launches. Nil in tests and
    /// wherever nothing should be written down.
    private let session: ReadingSessionStore?

    init(
        articles: any ArticleStore,
        queue: PendingOperationQueue,
        scope: ArticleQuery.Scope = .all,
        session: ReadingSessionStore? = nil,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { .now },
        searchDelay: Duration = ArticleListModel.searchDebounce
    ) {
        self.articles = articles
        self.queue = queue
        self.scope = scope
        self.session = session
        self.calendar = calendar
        self.now = now
        self.searchDelay = searchDelay
        // Read here rather than restored by `RootView` alongside the scope and
        // the open article, because Pane 2's first load starts from its own
        // `.task(id: scope)` and can win that race — a filter applied afterwards
        // would need a second fetch to take effect, and the list would visibly
        // change under the user at launch.
        if let stored = session?.load().readFilter {
            readFilter = stored
        }
    }

    /// The one value the fetch is built from. Scope, read filter, search, sort
    /// and limit are all already in `ArticleQuery`, so nothing else takes
    /// parameters.
    var query: ArticleQuery {
        ArticleQuery(
            scope: scope,
            readFilter: readFilter,
            searchText: searchText,
            sort: .newestFirst,
            limit: Self.fetchLimit
        )
    }

    // MARK: - Selection

    /// Points the list at a different feed or category.
    ///
    /// Clears the sticky article: it belongs to what was on screen, and leaving
    /// it set would splice a row from the old scope into the new one.
    ///
    /// Returns whether the scope actually moved, which is what tells the view
    /// whether a reload is owed — see the `task(id: scope)` it is called from.
    @discardableResult
    func setScope(_ newScope: ArticleQuery.Scope) -> Bool {
        guard newScope != scope else { return false }
        scope = newScope
        stickyArticleID = nil
        return true
    }

    /// Records that the reader was opened on an article. Replaces any previous
    /// sticky article, which is what makes opening a different one clear it.
    func open(_ id: String) {
        stickyArticleID = id
    }

    /// The bottom bar's unread/all toggle. Writes the choice down, so the next
    /// launch shows the list the user was actually looking at.
    func setReadFilter(_ filter: ArticleQuery.ReadFilter) {
        guard filter != readFilter else { return }
        readFilter = filter
        session?.setReadFilter(filter)
    }

    // MARK: - Loading

    /// Reloads for an edit to `searchText` — once the typing stops.
    ///
    /// Each call cancels the one before, so only the last edit in a burst
    /// reaches the store. An empty search loads straight away: clearing the
    /// field or closing search should snap the list back, and an unsearched
    /// load is the cheap, limited one.
    func searchTextChanged() {
        pendingSearch?.cancel()
        let delay = query.normalizedSearchText == nil ? nil : searchDelay
        pendingSearch = Task { [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            await self?.load()
        }
    }

    func load() async {
        loadToken += 1
        let token = loadToken
        let query = self.query

        do {
            var results = try await articles.rows(matching: query)
            let unread = try await articles.unreadCount(inScope: query.scope)

            if let sticky = try await stickyArticle(missingFrom: results, query: query) {
                results = Self.splice(sticky, into: results)
            }

            // A newer load started while this one was in the store. Its results
            // are the current ones; these are stale by definition.
            guard token == loadToken else { return }

            // Each output is written only when it moved. An `@Observable`
            // setter notifies on every assignment, equal value or not, and the
            // list reloads far more often than its contents change: on every
            // foreground, every sync and every reader pop. Each of those used
            // to invalidate everything reading these, the Liquid Glass bottom
            // bar included, and two loads landing in one frame were enough for
            // "glassEffect() tried to update multiple times per frame" (#123).
            assignIfChanged(\.matchCount, results.count)
            assignIfChanged(\.scopeUnreadCount, unread)
            assignIfChanged(
                \.groups,
                ArticleGrouping.groups(for: results, now: now(), calendar: calendar)
            )
            assignIfChanged(\.failure, nil)
        } catch {
            guard token == loadToken else { return }
            assignIfChanged(\.failure, error.localizedDescription)
        }
        assignIfChanged(\.hasLoaded, true)
    }

    /// Assigns only when the value differs, so observers see a change only
    /// when there is one. See `load()`.
    private func assignIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<ArticleListModel, Value>,
        _ value: Value
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    /// The opened article, when the read filter has just dropped it out from
    /// under the user.
    ///
    /// Nil under the `all` filter, because it's already in the results, and nil
    /// while a search is active — a typed search is the user looking for
    /// something else, and splicing in a row that doesn't match reads as a
    /// search bug rather than a courtesy.
    private func stickyArticle(
        missingFrom results: [ArticleRow],
        query: ArticleQuery
    ) async throws -> ArticleRow? {
        guard let stickyArticleID,
              query.readFilter == .unread,
              query.normalizedSearchText == nil,
              !results.contains(where: { $0.id == stickyArticleID })
        else { return nil }

        return try await articles.article(id: stickyArticleID)?.row
    }

    /// Puts the sticky article back where the user last saw it rather than at
    /// the end, so the row doesn't jump on return.
    nonisolated static func splice(
        _ article: ArticleRow,
        into results: [ArticleRow]
    ) -> [ArticleRow] {
        var results = results
        let index = results.firstIndex { $0.publishedAt < article.publishedAt } ?? results.count
        results.insert(article, at: index)
        return results
    }

    // MARK: - Read state

    /// The swipe action. Goes through the queue, so the change is pushed on the
    /// next sync instead of being reverted by it.
    func toggleRead(_ article: ArticleRow) async {
        do {
            try await queue.setRead(article.id, !article.isRead)
        } catch {
            failure = error.localizedDescription
            return
        }
        await load()
    }

    /// Marks everything unread in the current scope as read.
    ///
    /// Scope, not query: `markAllRead(in:)` resolves its own cutoff from
    /// `newestCrawledAt`, and the server call can honour neither the search
    /// field nor the row limit — so the local half mustn't either, or the two
    /// sides disagree about which articles were covered.
    ///
    /// Returns false when the scope had nothing unread and no operation was
    /// made, which is also the moment to skip the confirmation.
    @discardableResult
    func markAllRead() async -> Bool {
        let cutoff: Date?
        do {
            cutoff = try await queue.markAllRead(in: scope)
        } catch {
            failure = error.localizedDescription
            return false
        }
        await load()
        return cutoff != nil
    }
}
