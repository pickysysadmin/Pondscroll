//
//  MockGReaderAPI.swift
//  PondscrollTests
//

import Foundation
@testable import Pondscroll

/// A `GReaderAPI` that answers from canned data and records every call.
///
/// A locked class rather than an actor so a test can configure it and read its
/// log synchronously — `await mock.setTags(…)` on every line buries what each
/// test is actually about. `GReaderAPI` is the seam the sync engine depends on,
/// so this is the only thing standing in for a server in these suites.
nonisolated final class MockGReaderAPI: GReaderAPI, @unchecked Sendable {

    /// One call, in the order it was made. Ordering assertions — push before
    /// pull, categories before feeds — read straight off this.
    enum Call: Equatable {
        case authenticate
        case userInfo
        case subscriptions
        case tags
        case unreadCounts
        case itemIDs(stream: String, continuation: String?)
        /// `excluding` and `newerThan` are both recorded because the two pulls
        /// are told apart by them: the unread pull excludes `read` and must never
        /// carry an `ot`, the read backfill excludes nothing and usually does.
        case allItemIDs(stream: String, maximum: Int, excluding: String?, newerThan: Date?)
        case contents(ids: [String])
        case setRead(ids: [String], isRead: Bool)
        case markAllAsRead(stream: String, olderThan: Date)
    }

    private let lock = NSLock()
    private var log: [Call] = []

    // MARK: Canned responses

    var tagsResult: [TagDTO] = []
    var subscriptionsResult: [SubscriptionDTO] = []
    /// Long or decimal — `allItemIDs` canonicalizes, as the real client does.
    var unreadIDsResult: [String] = []
    /// What the read backfill sees: the pull that excludes nothing. Kept separate
    /// from `unreadIDsResult` so a test can give the server read articles this
    /// device has never held, which is the whole point of the backfill.
    var readIDsResult: [String] = []
    /// Set when the pull should report that it stopped at the ceiling.
    var isTruncatedResult = false
    /// Bodies, keyed by long-form id.
    var contentsResult: [String: ItemDTO] = [:]

    // MARK: Injected failures

    var tagsError: (any Error)?
    var subscriptionsError: (any Error)?
    var itemIDsError: (any Error)?
    /// Fails only the pull that excludes nothing — the read backfill — so a test
    /// can break it without also breaking the unread pull that runs first.
    var itemIDsErrorAfterUnreadPull: (any Error)?
    var setReadError: (any Error)?
    var markAllAsReadError: (any Error)?
    /// Fails the `contents` call for any batch whose first id matches, so a
    /// partial-failure pull can be tested without failing every batch.
    var contentsErrorAfterBatches: Int?

    private var contentsBatchCount = 0

    // MARK: Inspection

    var calls: [Call] { lock.withLock { log } }

    private func record(_ call: Call) {
        lock.withLock { log.append(call) }
    }

    // MARK: GReaderAPI

    func authenticate() async throws {
        record(.authenticate)
    }

    func userInfo() async throws -> UserInfoDTO {
        record(.userInfo)
        return UserInfoDTO(userId: "1", userName: "claude", userEmail: nil)
    }

    func subscriptions() async throws -> [SubscriptionDTO] {
        record(.subscriptions)
        if let subscriptionsError { throw subscriptionsError }
        return subscriptionsResult
    }

    func tags() async throws -> [TagDTO] {
        record(.tags)
        if let tagsError { throw tagsError }
        return tagsResult
    }

    func unreadCounts() async throws -> UnreadCountsDTO {
        record(.unreadCounts)
        return UnreadCountsDTO(max: 1000, counts: [])
    }

    func itemIDs(
        in stream: StreamID,
        excluding: StreamID?,
        limit: Int,
        continuation: String?,
        newerThan: Date?
    ) async throws -> ItemIDsDTO {
        record(.itemIDs(stream: stream.rawValue, continuation: continuation))
        if let itemIDsError { throw itemIDsError }
        return ItemIDsDTO(
            itemRefs: unreadIDsResult.map { ItemRefDTO(id: $0) },
            continuation: nil
        )
    }

    func allItemIDs(
        in stream: StreamID,
        excluding: StreamID?,
        pageSize: Int,
        maximum: Int,
        newerThan: Date?
    ) async throws -> ItemIDList {
        record(.allItemIDs(
            stream: stream.rawValue,
            maximum: maximum,
            excluding: excluding?.rawValue,
            newerThan: newerThan
        ))
        if let itemIDsError { throw itemIDsError }
        let isBackfill = stream == .read
        if isBackfill, let itemIDsErrorAfterUnreadPull { throw itemIDsErrorAfterUnreadPull }

        // The read stream is the backfill; `reading-list` excluding `read` is the
        // unread pull. Answering both from one list would let a backfill test pass
        // on ids the unread pull had already delivered.
        let source = isBackfill ? readIDsResult : unreadIDsResult
        let canonical = source.compactMap(ItemIdentifier.canonical)
        // Honour the ceiling the way the client does, so a test can drive
        // truncation either by setting the flag or by overrunning `maximum`.
        let capped = Array(canonical.prefix(maximum))
        return ItemIDList(
            ids: capped,
            isTruncated: isTruncatedResult || capped.count < canonical.count,
            // An id the canonicalizer refuses is dropped here exactly as the
            // real client drops it, so a test can hand one over and watch it
            // reach the report.
            discardedIDs: source.count - canonical.count
        )
    }

    func contents(ids: [String]) async throws -> [ItemDTO] {
        record(.contents(ids: ids))
        if let limit = contentsErrorAfterBatches {
            defer { contentsBatchCount += 1 }
            if contentsBatchCount >= limit { throw GReaderError.httpFailure(status: 503) }
        }
        return ids.compactMap { contentsResult[ItemIdentifier.canonical($0) ?? $0] }
    }

    func setRead(_ ids: [String], isRead: Bool) async throws {
        record(.setRead(ids: ids, isRead: isRead))
        if let setReadError { throw setReadError }
    }

    func markAllAsRead(in stream: StreamID, olderThan date: Date) async throws {
        record(.markAllAsRead(stream: stream.rawValue, olderThan: date))
        if let markAllAsReadError { throw markAllAsReadError }
    }
}

extension MockGReaderAPI.Call {
    var isPush: Bool {
        switch self {
        case .setRead, .markAllAsRead: true
        default: false
        }
    }

    var isPull: Bool {
        switch self {
        case .tags, .subscriptions, .itemIDs, .allItemIDs, .contents: true
        default: false
        }
    }
}
