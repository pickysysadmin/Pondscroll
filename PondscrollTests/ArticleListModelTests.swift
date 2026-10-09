//
//  ArticleListModelTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("Pane 2 list model")
@MainActor
struct ArticleListModelTests {

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    private struct Harness {
        let store: SwiftDataStore
        let queue: PendingOperationQueue
        let model: ArticleListModel
    }

    private func harness(scope: ArticleQuery.Scope = .all) throws -> Harness {
        let store = try makeTestStore()
        let queue = PendingOperationQueue(articles: store, operations: store)
        return Harness(
            store: store,
            queue: queue,
            model: ArticleListModel(
                articles: store,
                queue: queue,
                scope: scope,
                calendar: Self.calendar,
                now: { TestDate.reference }
            )
        )
    }

    @discardableResult
    private func seed(
        _ store: SwiftDataStore,
        _ number: Int64,
        feedID: String = "feed/2",
        title: String = "Title",
        body: String = "body text",
        published: Date = TestDate.reference,
        isRead: Bool = false
    ) async throws -> String {
        let id = Sample.itemID(number)
        try await store.upsert([
            Sample.item(
                id: id,
                feedID: feedID,
                title: title,
                published: published,
                crawled: published,
                body: body,
                isRead: isRead
            )
        ])
        return id
    }

    private func listedIDs(_ model: ArticleListModel) -> [String] {
        model.groups.flatMap { $0.articles.map(\.id) }
    }

    /// Looks a row up by id rather than by position. Two articles seeded with
    /// the same publish date have no defined order between them, so reaching for
    /// `groups.first?.articles.first` picks an arbitrary one of the two.
    private func snapshot(_ harness: Harness, _ id: String) async throws -> ArticleRow {
        try #require(try await harness.store.article(id: id)).row
    }

    // MARK: - Fetching

    @Test("The unread filter hides read articles; the all filter shows them")
    func readFilterSelectsRows() async throws {
        let harness = try harness()
        let unread = try await seed(harness.store, 1)
        let read = try await seed(harness.store, 2, isRead: true)

        await harness.model.load()
        #expect(listedIDs(harness.model) == [unread])

        harness.model.readFilter = .all
        await harness.model.load()
        #expect(Set(listedIDs(harness.model)) == [unread, read])
    }

    @Test("Rows arrive newest first and grouped by publish day")
    func rowsAreGroupedByPublishDay() async throws {
        let harness = try harness()
        let today = try await seed(harness.store, 1, published: TestDate.reference)
        let yesterday = try await seed(harness.store, 2, published: TestDate.daysAgo(1))

        await harness.model.load()

        #expect(harness.model.groups.map(\.title) == ["TODAY", "YESTERDAY"])
        #expect(listedIDs(harness.model) == [today, yesterday])
    }

    /// The store sorts on `publishedAt`, and so must the grouping — a row filed
    /// by `crawledAt` would sit under a header that contradicts it.
    @Test("Ordering follows publishedAt even when crawledAt disagrees")
    func orderingFollowsPublishedAt() async throws {
        let harness = try harness()
        // Crawled in the opposite order to their publish dates.
        let old = Sample.itemID(1)
        let recent = Sample.itemID(2)
        try await harness.store.upsert([
            Sample.item(id: old, published: TestDate.daysAgo(3), crawled: TestDate.reference),
            Sample.item(id: recent, published: TestDate.reference, crawled: TestDate.daysAgo(3)),
        ])

        await harness.model.load()

        #expect(listedIDs(harness.model) == [recent, old])
        #expect(harness.model.groups.first?.title == "TODAY")
    }

    @Test("Search filters the scope live, and the match count follows it")
    func searchFiltersTheScope() async throws {
        let harness = try harness()
        let match = try await seed(harness.store, 1, title: "Tesla in China")
        try await seed(harness.store, 2, title: "Something else", body: "no match here")

        await harness.model.load()
        #expect(harness.model.matchCount == 2)

        harness.model.searchText = "tesla"
        await harness.model.load()

        #expect(listedIDs(harness.model) == [match])
        #expect(harness.model.matchCount == 1)
        // The scope's unread count is what mark-all-as-read would cover, so the
        // search field must not move it.
        #expect(harness.model.scopeUnreadCount == 2)
    }

    @Test("A search edit waits out the debounce before it loads")
    func searchEditIsDebounced() async throws {
        let harness = try harness()
        let match = try await seed(harness.store, 1, title: "Tesla in China")
        try await seed(harness.store, 2, title: "Something else", body: "no match here")
        let model = ArticleListModel(
            articles: harness.store,
            queue: harness.queue,
            calendar: Self.calendar,
            now: { TestDate.reference },
            searchDelay: .milliseconds(50)
        )
        await model.load()

        model.searchText = "tesla"
        model.searchTextChanged()
        #expect(model.matchCount == 2)

        await model.pendingSearch?.value
        #expect(listedIDs(model) == [match])
    }

    @Test("Each search edit cancels the load the previous one scheduled")
    func searchEditSupersedesThePrevious() async throws {
        let harness = try harness()
        let match = try await seed(harness.store, 1, title: "Tesla in China")
        try await seed(harness.store, 2, title: "Something else", body: "no match here")
        let model = ArticleListModel(
            articles: harness.store,
            queue: harness.queue,
            calendar: Self.calendar,
            now: { TestDate.reference },
            searchDelay: .milliseconds(50)
        )

        var superseded: [Task<Void, Never>] = []
        for text in ["t", "te", "tes", "tesl"] {
            model.searchText = text
            model.searchTextChanged()
            superseded.append(try #require(model.pendingSearch))
        }
        model.searchText = "tesla"
        model.searchTextChanged()
        await model.pendingSearch?.value

        #expect(superseded.filter { !$0.isCancelled }.isEmpty)
        #expect(listedIDs(model) == [match])
    }

    // A debounce that never ends: if clearing waited for it, the time limit is
    // what fails the test.
    @Test("Clearing the search loads at once and drops the pending search",
          .timeLimit(.minutes(1)))
    func clearingSearchSkipsTheDebounce() async throws {
        let harness = try harness()
        try await seed(harness.store, 1, title: "Tesla in China")
        try await seed(harness.store, 2, title: "Something else", body: "no match here")
        let model = ArticleListModel(
            articles: harness.store,
            queue: harness.queue,
            calendar: Self.calendar,
            now: { TestDate.reference },
            searchDelay: .seconds(3600)
        )

        model.searchText = "tesla"
        model.searchTextChanged()
        let typed = try #require(model.pendingSearch)

        model.searchText = ""
        model.searchTextChanged()
        await model.pendingSearch?.value

        #expect(typed.isCancelled)
        #expect(model.matchCount == 2)
    }

    @Test("The scope's unread count ignores the read filter too")
    func scopeUnreadCountIgnoresTheReadFilter() async throws {
        let harness = try harness()
        try await seed(harness.store, 1)
        try await seed(harness.store, 2, isRead: true)

        harness.model.readFilter = .all
        await harness.model.load()

        #expect(harness.model.matchCount == 2)
        #expect(harness.model.scopeUnreadCount == 1)
    }

    // MARK: - Read state

    /// The regression this chunk exists to avoid. A store write with no queued
    /// push is reverted by the next sync's read-by-absence pass.
    @Test("A swipe writes locally and queues a push, never just the store")
    func togglingReadGoesThroughTheQueue() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.load()

        await harness.model.toggleRead(try await snapshot(harness, id))

        #expect(try await harness.store.article(id: id)?.isRead == true)
        let pending = try await harness.queue.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.kind == .markRead)
        #expect(pending.first?.targetID == id)
    }

    @Test("Toggling a read article back queues a markUnread")
    func togglingBackQueuesTheReverse() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1, isRead: true)
        harness.model.readFilter = .all
        await harness.model.load()

        await harness.model.toggleRead(try await snapshot(harness, id))

        #expect(try await harness.store.article(id: id)?.isRead == false)
        #expect(try await harness.queue.pending().first?.kind == .markUnread)
    }

    // MARK: - Sticky read

    @Test("The opened article stays listed after it's read, under the unread filter")
    func stickyArticleSurvivesBeingRead() async throws {
        let harness = try harness()
        let opened = try await seed(harness.store, 1, published: TestDate.reference)
        let other = try await seed(harness.store, 2, published: TestDate.daysAgo(1))

        await harness.model.load()
        harness.model.open(opened)
        await harness.model.toggleRead(try await snapshot(harness, opened))

        // Still there, still in publish order rather than appended at the end.
        #expect(listedIDs(harness.model) == [opened, other])
        #expect(try await harness.store.article(id: opened)?.isRead == true)
    }

    @Test("Opening a different article drops the previous sticky row")
    func openingAnotherArticleClearsTheSticky() async throws {
        let harness = try harness()
        let first = try await seed(harness.store, 1, published: TestDate.reference)
        let second = try await seed(harness.store, 2, published: TestDate.daysAgo(1))

        await harness.model.load()
        harness.model.open(first)
        await harness.model.toggleRead(try await snapshot(harness, first))
        #expect(listedIDs(harness.model) == [first, second])

        harness.model.open(second)
        await harness.model.load()

        #expect(listedIDs(harness.model) == [second])
    }

    @Test("Choosing a different feed or category clears the sticky row")
    func changingScopeClearsTheSticky() async throws {
        let harness = try harness(scope: .feed("feed/2"))
        let opened = try await seed(harness.store, 1, feedID: "feed/2")
        try await seed(harness.store, 2, feedID: "feed/3")

        await harness.model.load()
        harness.model.open(opened)
        await harness.model.toggleRead(try await snapshot(harness, opened))
        #expect(listedIDs(harness.model) == [opened])

        harness.model.setScope(.feed("feed/3"))
        await harness.model.load()

        #expect(harness.model.stickyArticleID == nil)
        #expect(listedIDs(harness.model) == [Sample.itemID(2)])
    }

    /// A typed search is the user looking for something else; a spliced row that
    /// doesn't match reads as a broken search rather than a courtesy.
    @Test("A sticky row is not spliced into search results")
    func stickyIsNotSplicedWhileSearching() async throws {
        let harness = try harness()
        let opened = try await seed(
            harness.store, 1, title: "Tesla in China", published: TestDate.reference
        )
        try await seed(
            harness.store,
            2,
            title: "Passkey attacks",
            body: "tesla is not in here",
            published: TestDate.daysAgo(1)
        )

        await harness.model.load()
        harness.model.open(opened)
        await harness.model.toggleRead(try await snapshot(harness, opened))

        harness.model.searchText = "passkey"
        await harness.model.load()

        #expect(listedIDs(harness.model) == [Sample.itemID(2)])
    }

    @Test("The all filter already lists the sticky article, so it isn't spliced twice")
    func stickyIsNotDuplicatedUnderTheAllFilter() async throws {
        let harness = try harness()
        let opened = try await seed(harness.store, 1)

        await harness.model.load()
        harness.model.open(opened)
        await harness.model.toggleRead(try await snapshot(harness, opened))

        harness.model.readFilter = .all
        await harness.model.load()

        #expect(listedIDs(harness.model) == [opened])
    }

    @Test("Sticky read never writes read state of its own")
    func stickyDoesNotMutateReadState() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)

        await harness.model.load()
        harness.model.open(id)
        await harness.model.load()

        #expect(try await harness.store.article(id: id)?.isRead == false)
        #expect(try await harness.queue.pending().isEmpty)
    }

    // MARK: - Mark all as read

    @Test("Mark all as read covers the scope and nothing outside it")
    func markAllReadIsScoped() async throws {
        let harness = try harness(scope: .feed("feed/2"))
        let inScope = try await seed(harness.store, 1, feedID: "feed/2")
        let outOfScope = try await seed(harness.store, 2, feedID: "feed/3")

        await harness.model.load()
        #expect(await harness.model.markAllRead())

        #expect(try await harness.store.article(id: inScope)?.isRead == true)
        #expect(try await harness.store.article(id: outOfScope)?.isRead == false)

        let pending = try await harness.queue.pending()
        #expect(pending.count == 1)
        #expect(pending.first?.kind == .markAllRead)
        #expect(pending.first?.streamID == StreamID.feed("feed/2").rawValue)
    }

    /// The server call can honour neither a search filter nor a row limit, so
    /// the local half mustn't either — otherwise the two sides disagree about
    /// which articles were covered.
    @Test("Mark all as read ignores whatever the search field was narrowing")
    func markAllReadIgnoresSearch() async throws {
        let harness = try harness()
        let matching = try await seed(harness.store, 1, title: "Tesla in China")
        let notMatching = try await seed(harness.store, 2, title: "Passkey attacks", body: "nothing")

        harness.model.searchText = "tesla"
        await harness.model.load()
        #expect(listedIDs(harness.model) == [matching])

        #expect(await harness.model.markAllRead())

        #expect(try await harness.store.article(id: matching)?.isRead == true)
        #expect(try await harness.store.article(id: notMatching)?.isRead == true)
    }

    @Test("Mark all as read reports nothing to do when the scope has no unread")
    func markAllReadIsANoOpOnAnEmptyScope() async throws {
        let harness = try harness()
        try await seed(harness.store, 1, isRead: true)

        await harness.model.load()
        #expect(harness.model.scopeUnreadCount == 0)

        #expect(await harness.model.markAllRead() == false)
        #expect(try await harness.queue.pending().isEmpty)
    }

    @Test("The queued cutoff is the scope's newest crawl time, not the clock")
    func markAllReadQueuesTheScopesCutoff() async throws {
        let harness = try harness()
        try await seed(harness.store, 1, published: TestDate.daysAgo(3))
        try await seed(harness.store, 2, published: TestDate.daysAgo(1))

        await harness.model.load()
        #expect(await harness.model.markAllRead())

        let cutoff = try #require(try await harness.queue.pending().first?.beforeTimestamp)
        #expect(abs(cutoff.timeIntervalSince(TestDate.daysAgo(1))) < 1)
    }

    // MARK: - Splice ordering

    @Test("A spliced row goes back where it was, not on the end")
    func spliceKeepsPublishOrder() {
        func snapshot(_ number: Int64, _ published: Date) -> ArticleRow {
            ArticleRow(
                id: Sample.itemID(number),
                feedID: "feed/2",
                title: "Title",
                publishedAt: published,
                isRead: false
            )
        }

        let existing = [
            snapshot(1, TestDate.reference),
            snapshot(3, TestDate.daysAgo(2)),
        ]
        let middle = snapshot(2, TestDate.daysAgo(1))

        #expect(
            ArticleListModel.splice(middle, into: existing).map(\.id)
                == [Sample.itemID(1), Sample.itemID(2), Sample.itemID(3)]
        )
        // Oldest of the lot goes last rather than being dropped.
        #expect(
            ArticleListModel.splice(snapshot(4, TestDate.daysAgo(5)), into: existing).map(\.id).last
                == Sample.itemID(4)
        )
    }

    // MARK: - Remembering the filter

    /// Part of Issue 32: coming back to the unread list after having deliberately
    /// switched to all articles is the same lost place in a smaller way.
    @Test("The filter is written down when it changes and read back at launch")
    func readFilterSurvivesRelaunch() throws {
        let store = try makeTestStore()
        let queue = PendingOperationQueue(articles: store, operations: store)
        let session = ReadingSessionStore(storage: InMemorySettingsStore())

        let first = ArticleListModel(articles: store, queue: queue, session: session)
        #expect(first.readFilter == .unread)
        first.setReadFilter(.all)

        // A second model over the same storage is what a relaunch looks like.
        let second = ArticleListModel(articles: store, queue: queue, session: session)
        #expect(second.readFilter == .all)
    }

    /// Assigning the property is the test-only path; only the setter persists,
    /// and the seed at init must not write the value it just read back out.
    @Test("A model with nowhere to write the filter still works")
    func readFilterWithoutASession() throws {
        let store = try makeTestStore()
        let queue = PendingOperationQueue(articles: store, operations: store)
        let model = ArticleListModel(articles: store, queue: queue)

        model.setReadFilter(.all)
        #expect(model.readFilter == .all)
    }
}
