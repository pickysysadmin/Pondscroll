//
//  ArticleReaderModel.swift
//  Pondscroll
//

import Foundation

/// What Pane 3 shows, and the only place the reader changes read state.
///
/// **Marking read on open goes through `PendingOperationQueue`**, never
/// `ArticleStore.setRead`: the store call writes locally without queueing a
/// push, so the next sync's read-by-absence pass would revert it. The store's
/// setter stays the sync engine's alone.
///
/// One instance for the whole app, built in `AppEnvironment` alongside the list
/// model, rather than one per pushed reader — the reader is a single screen that
/// changes which article it points at.
///
/// **No `@Query`.** `ArticleStore.article(id:)` already answers "one article by
/// id", which is the reader's entire read path.
@MainActor
@Observable
final class ArticleReaderModel {

    private let articles: any ArticleStore
    private let queue: PendingOperationQueue

    private(set) var article: ArticleSnapshot?
    private(set) var failure: String?

    /// Same guard as `ArticleListModel.load()`. The next-article button can
    /// retrigger `open(_:)` faster than the store answers, and the completion
    /// order isn't the order the calls were made in.
    private var loadToken = 0

    init(articles: any ArticleStore, queue: PendingOperationQueue) {
        self.articles = articles
        self.queue = queue
    }

    /// Loads an article and marks it read.
    ///
    /// Re-reads the snapshot after the queue write rather than flipping
    /// `isRead` locally, so what the bottom bar shows is what the cache holds.
    func open(_ id: String) async {
        loadToken += 1
        let token = loadToken
        if article?.id != id {
            article = nil
            failure = nil
        }

        do {
            guard let stored = try await articles.article(id: id) else {
                guard token == loadToken else { return }
                article = nil
                failure = "That article is no longer in the cache."
                return
            }

            var snapshot = stored
            if !snapshot.isRead {
                try await queue.setRead(id, true)
                snapshot = try await articles.article(id: id) ?? snapshot
            }

            guard token == loadToken else { return }
            article = snapshot
            failure = nil
        } catch {
            guard token == loadToken else { return }
            failure = error.localizedDescription
        }
    }

    /// The bottom bar's read/unread dot. Same queue as everything else, so
    /// marking an article unread in the reader survives the next sync.
    func toggleRead() async {
        guard let article else { return }
        do {
            try await queue.setRead(article.id, !article.isRead)
            self.article = try await articles.article(id: article.id) ?? article
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    /// The id after `id` in what Pane 2 is currently showing.
    ///
    /// **Takes Pane 2's groups rather than re-querying the store.** The list is
    /// already narrowed by scope, read filter and the search field; a fresh
    /// query would answer with articles that aren't on screen, and "next"
    /// would disagree with the list the user came from.
    ///
    /// Nil at the end of the list, which is what disables the button.
    nonisolated static func next(after id: String, in groups: [ArticleGroup]) -> String? {
        let ids = groups.flatMap { $0.articles.map(\.id) }
        guard let index = ids.firstIndex(of: id), index + 1 < ids.count else { return nil }
        return ids[index + 1]
    }
}
