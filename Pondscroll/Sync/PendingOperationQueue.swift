//
//  PendingOperationQueue.swift
//  Pondscroll
//

import Foundation

/// What a drain accomplished.
nonisolated struct PushReport: Sendable, Equatable {
    /// Operations the server acknowledged and that have been dropped.
    var pushed = 0
    /// Operations still queued — either because a push failed or because it
    /// never ran.
    var remaining = 0
    /// Why the drain stopped, if it did. A string rather than the error itself
    /// so the report stays a plain `Sendable` value; nothing branches on it.
    var failure: String?

    var didFail: Bool { failure != nil }
}

/// Local read-state changes, applied immediately and pushed later.
///
/// Every mutation writes to the store *and* enqueues, in that order, so the UI
/// reflects a tap without waiting on the network and an offline change isn't
/// lost. The queue drains on the next sync and survives relaunch, because the
/// operations are rows in the same container as the articles.
actor PendingOperationQueue {

    private let articles: any ArticleStore
    private let operations: any PendingOperationStore
    /// Injected so tests don't depend on the wall clock.
    private let now: @Sendable () -> Date

    init(
        articles: any ArticleStore,
        operations: any PendingOperationStore,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.articles = articles
        self.operations = operations
        self.now = now
    }

    // MARK: - Enqueuing

    /// Marks one article read or unread.
    func setRead(_ id: String, _ isRead: Bool) async throws {
        guard let canonical = ItemIdentifier.canonical(id) else { return }

        try await articles.setRead(canonical, isRead)
        try await operations.enqueue(
            PendingOperationSnapshot(
                id: UUID(),
                kind: isRead ? .markRead : .markUnread,
                targetID: canonical,
                streamID: nil,
                beforeTimestamp: nil,
                createdAt: now()
            )
        )
    }

    /// Marks everything currently unread in a scope as read.
    ///
    /// The cutoff is the newest `crawledAt` in that scope, never `.now`. `.now`
    /// would also sweep up whatever the server ingested between the tap and the
    /// request landing — articles the user never had a chance to see.
    ///
    /// Returns the cutoff that was queued, or nil when the scope had nothing
    /// unread and no operation was made.
    /// **Never later than now, either.** The cutoff comes from a single row —
    /// `newestCrawledAt` sorts descending and fetches one — so whatever the
    /// newest unread article claims becomes the bound for the entire scope, and
    /// it goes to the server as a `ts` that marks everything older read on every
    /// device. `Article.crawledAt` is bounded where it is stored, and this
    /// bounds it again where it is used: the store is durable, so a row written
    /// by an older build carries its value forward regardless of what the
    /// mapping does now.
    @discardableResult
    func markAllRead(in scope: ArticleQuery.Scope) async throws -> Date? {
        guard let newest = try await articles.newestCrawledAt(inScope: scope) else { return nil }
        let cutoff = min(newest, now())

        // Local and remote have to agree on which articles this covers, so both
        // sides work from the same scope — no search text, no limit. The server
        // call is scope-wide and can't honour either.
        let ids = try await articles.unreadIDs(inScope: scope)
        try await articles.setRead(Array(ids), true)

        try await operations.enqueue(
            PendingOperationSnapshot(
                id: UUID(),
                kind: .markAllRead,
                targetID: nil,
                streamID: Self.stream(for: scope).rawValue,
                beforeTimestamp: cutoff,
                createdAt: now()
            )
        )
        return cutoff
    }

    /// The queue as it stands. The sync engine reads this after a drain to work
    /// out which articles its pull must leave alone.
    func pending() async throws -> [PendingOperationSnapshot] {
        try await operations.pendingOperations()
    }

    // MARK: - Draining

    /// Pushes queued operations to the server, oldest first, dropping each one
    /// the server accepts.
    ///
    /// Consecutive single-article operations of the same kind go in one
    /// `edit-tag` call. Order is otherwise preserved exactly: a `markAllRead`
    /// followed by un-reading one article means something different from the
    /// reverse, and the server has no way to reconstruct the intent.
    ///
    /// A failure stops the drain rather than skipping past it, for the same
    /// reason. It is reported, not thrown — the pull that follows is still worth
    /// running, and an unreachable server shouldn't leave the user with no sync
    /// at all.
    func drain(pushingTo api: any GReaderAPI) async -> PushReport {
        var report = PushReport()

        let queued: [PendingOperationSnapshot]
        do {
            queued = try await operations.pendingOperations()
        } catch {
            return PushReport(pushed: 0, remaining: 0, failure: error.localizedDescription)
        }

        var index = 0
        while index < queued.count {
            let operation = queued[index]

            do {
                switch operation.kind {
                case .markRead, .markUnread:
                    // Take the whole run of same-kind operations at once.
                    var batch: [PendingOperationSnapshot] = []
                    while index < queued.count, queued[index].kind == operation.kind {
                        batch.append(queued[index])
                        index += 1
                    }
                    let ids = batch.compactMap(\.targetID)
                    if !ids.isEmpty {
                        try await api.setRead(ids, isRead: operation.kind == .markRead)
                    }
                    try await operations.removeOperations(batch.map(\.id))
                    report.pushed += batch.count

                case .markAllRead:
                    index += 1
                    guard let streamID = operation.streamID,
                          let cutoff = operation.beforeTimestamp else {
                        // Neither is optional in practice; a row missing one
                        // can't be pushed and would block the queue forever.
                        try await operations.removeOperations([operation.id])
                        continue
                    }
                    try await api.markAllAsRead(in: StreamID(streamID), olderThan: cutoff)
                    try await operations.removeOperations([operation.id])
                    report.pushed += 1
                }
            } catch {
                report.failure = error.localizedDescription
                break
            }
        }

        report.remaining = max(0, queued.count - report.pushed)
        return report
    }

    // MARK: - Scope

    /// The stream a scope maps to on the wire.
    static func stream(for scope: ArticleQuery.Scope) -> StreamID {
        switch scope {
        case .all: .readingList
        case .category(let id): .category(id)
        case .feed(let id): .feed(id)
        }
    }
}
