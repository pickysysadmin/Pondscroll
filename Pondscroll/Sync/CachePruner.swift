//
//  CachePruner.swift
//  Pondscroll
//

import Foundation

/// Drops read articles once they're older than the retention setting.
///
/// Unread articles are never pruned at any age — the cache is what makes the
/// reader work offline, and an unread article the user hasn't got to yet is
/// exactly the thing they'd notice missing.
actor CachePruner {

    /// Matches the Chunk 7 slider. 0 means "keep nothing once it's read".
    static let retentionRange = 0...30
    static let defaultRetentionDays = 30

    private let articles: any ArticleStore
    private let retentionDays: Int

    init(articles: any ArticleStore, retentionDays: Int = CachePruner.defaultRetentionDays) {
        self.articles = articles
        // Clamped rather than trusted: the setting round-trips through iCloud
        // key-value storage, where another device's build could write anything.
        self.retentionDays = min(max(retentionDays, Self.retentionRange.lowerBound),
                                 Self.retentionRange.upperBound)
    }

    /// Deletes read articles crawled more than `retentionDays` before `now`.
    ///
    /// The boundary is exclusive — an article crawled exactly on it survives —
    /// and it's measured on `crawledAt`, so a feed that backfills old posts
    /// doesn't lose them the moment they're read.
    func prune(now: Date = .now) async throws {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        try await articles.prune(readBefore: cutoff)
    }
}
