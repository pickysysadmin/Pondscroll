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

    private let articles: any ArticleStore
    private var policy: RetentionPolicy

    init(articles: any ArticleStore, policy: RetentionPolicy = .default) {
        self.articles = articles
        self.policy = policy
    }

    /// The Settings picker lands here.
    ///
    /// It changes what the *next* prune does and deletes nothing itself. `never`
    /// means "delete every read article", and the next prune runs at the end of
    /// the next sync — the launch sync or a pull-to-refresh.
    func setPolicy(_ policy: RetentionPolicy) {
        self.policy = policy
    }

    /// The window the read backfill uses, read by `SyncEngine`.
    ///
    /// It comes from here rather than from a second copy in the engine because
    /// the two windows have to be the same number. Keeping and backfilling are
    /// one setting: were the backfill deeper, every prune would saw off what the
    /// last sync fetched and the next sync would fetch it again; were it
    /// shallower, the extra retention would describe a window nothing fills.
    var currentPolicy: RetentionPolicy { policy }

    /// Deletes read articles read more than the policy's window before `now`.
    ///
    /// The boundary is exclusive, so an article read exactly on it survives —
    /// which is what makes `never` mean "at the next sync" rather than "the
    /// instant you finish reading".
    ///
    /// `always` returns without touching the store. Deliberately not a cutoff in
    /// the distant past: that would still walk every row to delete nothing.
    func prune(now: Date = .now) async throws {
        guard let cutoff = policy.cutoff(from: now) else { return }
        try await articles.prune(readBefore: cutoff)
    }
}
