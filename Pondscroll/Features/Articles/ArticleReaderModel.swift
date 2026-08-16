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

    /// How far through the body the reader has scrolled, 0…1.
    ///
    /// **`nil` means "don't draw a meter"** — either nothing has been measured
    /// yet, or the document is shorter than the viewport and there is no
    /// progress to make. A `Double` alone couldn't say that: `0` and `1` are
    /// both positions a reader can genuinely be at.
    ///
    /// Written by `ArticleWebView`'s script message handler, which is the only
    /// thing that can see a `WKWebView`'s scroll offset on both platforms — see
    /// `ReaderDocument.progressScript`.
    private(set) var scrollProgress: Double?

    /// Where the document about to be loaded should be scrolled to, 0…1, or nil
    /// to open at the top.
    ///
    /// Read out of the cache on `open(_:)`, which is what makes a cold launch
    /// after iOS has killed the app land where the reader stopped rather than at
    /// the headline. Cleared when the full-text toggle replaces the body, since
    /// the stored fraction was measured against the document being replaced.
    private(set) var restoreProgress: Double?

    /// The article the live `scrollProgress` belongs to, and the value already
    /// written for it. Together they keep `flushScrollProgress()` from writing
    /// one article's position onto another, and from writing at all when
    /// nothing has moved since the last flush.
    private var progressArticleID: String?
    private var persistedProgress: Double?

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
        // Before anything is read back, because the article being left may have
        // moved since its last flush and this is the read that would overwrite
        // that position with a stale one.
        await flushScrollProgress()
        scrollProgress = nil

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
                restoreProgress = nil
                progressArticleID = nil
                persistedProgress = nil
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
            // Set on every open, not only on a change of article: backing out to
            // Pane 2 and tapping the same row builds a new web view, which loads
            // the document again and needs telling where to go.
            restoreProgress = snapshot.readingProgress
            persistedProgress = snapshot.readingProgress
            progressArticleID = snapshot.id
        } catch {
            guard token == loadToken else { return }
            failure = error.localizedDescription
        }
    }

    // MARK: - Reading progress

    /// Takes what the document reported, or `nil` to blank the meter.
    ///
    /// The script already clamps, and this clamps again: the value arrives from
    /// JavaScript running against a feed's own HTML, and a view that multiplies
    /// a width by it should never be handed something outside 0…1.
    ///
    /// Anything negative — the script's `-1` for an unscrollable document, or a
    /// rubber-band overshoot that escaped the clamp — blanks it.
    func reportScrollProgress(_ value: Double?) {
        guard let value, value >= 0, value.isFinite else {
            scrollProgress = nil
            return
        }
        scrollProgress = min(1, value)
    }

    /// Writes the live position into the cache, so the next launch can scroll
    /// back to it.
    ///
    /// **Called at the edges of a reading, never per frame.** The document
    /// reports once per animation frame while a finger is moving; a SwiftData
    /// save at that rate would be the most expensive thing in the app. The
    /// callers are `open(_:)` above, the reader's disappearance, and the app
    /// leaving the foreground — the last of which is the one that matters, since
    /// a suspended app is what iOS kills.
    ///
    /// A `nil` `scrollProgress` writes nothing rather than clearing the stored
    /// value: nil means "nothing measured" — a document still loading, or one
    /// shorter than the viewport — and neither is evidence that the reader went
    /// back to the top.
    func flushScrollProgress() async {
        guard let id = progressArticleID, let value = scrollProgress else { return }
        guard value != persistedProgress else { return }
        do {
            try await articles.setReadingProgress(value, id: id)
            persistedProgress = value
        } catch {
            // Deliberately silent. Failing to record a scroll position is worth
            // nothing on screen: `failure` blanks the reader, and the article
            // itself is fine — the cost is landing at the top next time.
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

    /// The reading estimate for the body on screen, computed once per document.
    ///
    /// **The cache is the point, not an optimisation.** `ArticleReaderView`
    /// reaches this from `body` (via the byline), and the progress meter's
    /// per-frame writes to `scrollProgress` re-run that `body` — so a plain
    /// recompute re-scans the whole feed-supplied article on every animation
    /// frame while a finger is moving. Measured at ~230 ms a frame for a
    /// one-megabyte body against a 16.7 ms budget, and `contentHTML` arrives
    /// from the feed with no size cap at all.
    ///
    /// Keyed on `documentID` rather than the HTML string for the same reason
    /// the web view is: the string changes with every font-size tap, while the
    /// original/extracted toggle — the one body change that matters here — is
    /// exactly what `documentID` already distinguishes. `speed` is part of the
    /// key because the reader can change words-per-minute without the document
    /// changing.
    ///
    /// `@ObservationIgnored` is required, not tidiness: writing an observed
    /// property from inside a `body` evaluation would invalidate the view that
    /// is mid-evaluation and spin.
    @ObservationIgnored
    private var cachedEstimate: (documentID: String, speed: Int, value: ReadingEstimate)?

    func estimate(speed: Int) -> ReadingEstimate {
        let id = documentID
        if let cachedEstimate, cachedEstimate.documentID == id, cachedEstimate.speed == speed {
            return cachedEstimate.value
        }
        let value = ReadingEstimate.of(html: bodyHTML, speed: speed)
        cachedEstimate = (id, speed, value)
        return value
    }

    var hasExtraction: Bool { article?.extractedHTML != nil }

    /// Local first, then whatever remote services Settings has usable.
    var availableSources: [ExtractionSource] { extractor.availableSources }

    /// The bottom-bar button's primary tap.
    ///
    /// Toggles when there's something to toggle between, and otherwise runs the
    /// default extractor — on-device unless Settings names another one. Every
    /// source is still a long-press away.
    func toggleFullText() async {
        // The stored fraction was measured against the body being replaced, and
        // the swap reloads the document — without this the reader would be
        // scrolled to the old body's position in the new one.
        restoreProgress = nil
        if isShowingExtracted {
            isShowingExtracted = false
            extractionFailure = nil
        } else if hasExtraction {
            isShowingExtracted = true
            extractionFailure = nil
        } else {
            await extract(using: extractor.defaultSource)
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
        // Same reason as the toggle above: a successful extraction replaces the
        // body, so the fraction measured against the old one no longer points
        // anywhere meaningful.
        restoreProgress = nil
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
}
