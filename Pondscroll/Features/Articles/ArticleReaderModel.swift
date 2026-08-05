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
    private let extractor: any FullTextExtracting

    private(set) var article: ArticleSnapshot?
    private(set) var failure: String?

    /// Whether the body on screen is the extraction or the feed's own content.
    ///
    /// Set on open from whether an extraction is already cached: having
    /// extracted an article once, coming back to it and getting the stub again
    /// would be a regression rather than a choice.
    private(set) var isShowingExtracted = false
    private(set) var isExtracting = false
    /// Kept apart from `failure`, which means "this article couldn't be opened"
    /// and blanks the whole screen. A failed extraction leaves the original
    /// perfectly readable.
    private(set) var extractionFailure: String?

    /// Same guard as `ArticleListModel.load()`. The next-article button can
    /// retrigger `open(_:)` faster than the store answers, and the completion
    /// order isn't the order the calls were made in.
    private var loadToken = 0

    init(
        articles: any ArticleStore,
        queue: PendingOperationQueue,
        extractor: any FullTextExtracting
    ) {
        self.articles = articles
        self.queue = queue
        self.extractor = extractor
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
            extractionFailure = nil
            isShowingExtracted = false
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
            isShowingExtracted = snapshot.extractedHTML != nil
        } catch {
            guard token == loadToken else { return }
            failure = error.localizedDescription
        }
    }

    // MARK: - Full text

    /// The body the web view should be showing.
    var bodyHTML: String {
        guard let article else { return "" }
        if isShowingExtracted, let extracted = article.extractedHTML { return extracted }
        return article.contentHTML
    }

    /// What `ArticleWebView` reloads on.
    ///
    /// **Two values per article, not one.** Chunk 6 made the web view reload on
    /// `documentID` and never on the HTML string, because the string changes
    /// with every font-size tap and reloading for that would drop the scroll
    /// position and re-request every image. Switching between the original and
    /// the extraction is the one body change that *does* need a reload, so it
    /// gets its own id.
    var documentID: String {
        guard let article else { return "" }
        return isShowingExtracted ? "\(article.id)|extracted" : "\(article.id)|original"
    }

    var hasExtraction: Bool { article?.extractedHTML != nil }

    /// Local first, then whatever remote services Settings has usable.
    var availableSources: [ExtractionSource] { extractor.availableSources }

    /// The bottom-bar button's primary tap.
    ///
    /// Toggles when there's something to toggle between, and otherwise runs the
    /// on-device extractor — which is what "local extraction runs first" means
    /// in practice. The remote services are a long-press away.
    func toggleFullText() async {
        if isShowingExtracted {
            isShowingExtracted = false
            extractionFailure = nil
        } else if hasExtraction {
            isShowingExtracted = true
            extractionFailure = nil
        } else {
            await extract(using: .local)
        }
    }

    /// Runs one extractor and caches what it returns.
    ///
    /// The result goes through `ArticleStore.setExtractedHTML` and the snapshot
    /// is re-read, rather than being held in the view model: the cache is what
    /// survives closing the reader, and re-reading is what keeps the two from
    /// disagreeing. A failure leaves the original body showing and says why.
    func extract(using source: ExtractionSource) async {
        guard let current = article, !isExtracting else { return }
        guard let url = current.url else {
            extractionFailure = ExtractionError.noArticleURL.localizedDescription
            return
        }

        isExtracting = true
        extractionFailure = nil
        defer { isExtracting = false }

        do {
            let extracted = try await extractor.extract(from: url, using: source)
            try await articles.setExtractedHTML(extracted.html, id: current.id)
            // The reader may have moved on to another article while this ran.
            guard article?.id == current.id else { return }
            article = try await articles.article(id: current.id) ?? current
            isShowingExtracted = true
        } catch {
            guard article?.id == current.id else { return }
            extractionFailure = error.localizedDescription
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
