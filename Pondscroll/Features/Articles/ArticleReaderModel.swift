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
    /// Nil in a test launch, and wherever recognising image text isn't wanted
    /// at all. See `refreshImageText()`.
    private let imageText: (any ImageTextCounting)?
    /// Read at the moment a count would start, so a change in Settings takes
    /// effect from the next body without anything being rebuilt.
    private let countsImageText: @MainActor () -> Bool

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

    /// Same guard as `ArticleListModel.load()`. Closing one article and opening
    /// another can retrigger `open(_:)` faster than the store answers, and the
    /// completion order isn't the order the calls were made in.
    private var loadToken = 0

    init(
        articles: any ArticleStore,
        queue: PendingOperationQueue,
        extractor: any FullTextExtracting,
        imageText: (any ImageTextCounting)? = nil,
        countsImageText: @escaping @MainActor () -> Bool = { true }
    ) {
        self.articles = articles
        self.queue = queue
        self.extractor = extractor
        self.imageText = imageText
        self.countsImageText = countsImageText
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
            bodyHTML = ""
            failure = nil
            extractionFailure = nil
            isShowingExtracted = false
        }

        do {
            guard let stored = try await articles.article(id: id) else {
                guard token == loadToken else { return }
                article = nil
                bodyHTML = ""
                wordCount = nil
                failure = "That article is no longer in the cache."
                restoreProgress = nil
                progressArticleID = nil
                persistedProgress = nil
                refreshImageText()
                return
            }

            var snapshot = stored
            if !snapshot.isRead {
                try await queue.setRead(id, true)
                snapshot = try await articles.article(id: id) ?? snapshot
            }

            // Counted before the article is published, not after. The byline is
            // baked into the document (`ReaderDocument.Header`), so a count that
            // landed later would change the header and reload a document already
            // being rendered — re-requesting every image in it. The reader shows
            // nothing during this scan, which is what it was showing anyway
            // while the store was being read.
            let prepared = await Self.prepare(
                snapshot.extractedHTML ?? snapshot.contentHTML,
                title: snapshot.title
            )

            guard token == loadToken else { return }
            article = snapshot
            bodyHTML = prepared.body
            wordCount = prepared.words
            failure = nil
            isShowingExtracted = snapshot.extractedHTML != nil
            // Set on every open, not only on a change of article: backing out to
            // Pane 2 and tapping the same row builds a new web view, which loads
            // the document again and needs telling where to go.
            restoreProgress = snapshot.readingProgress
            persistedProgress = snapshot.readingProgress
            progressArticleID = snapshot.id
            refreshImageText()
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

    /// The body the web view should be showing: the feed's content or the
    /// extraction, with each image's hover text folded in under it (#119).
    ///
    /// **Stored, not derived.** The reader's `body` builds the document from
    /// this, and that runs once per animation frame while the progress meter
    /// moves; `ImageNotes` walks the whole body, so it runs once, off the main
    /// actor, in the same three places that set `wordCount` — see
    /// `prepare(_:title:)`.
    private(set) var bodyHTML = ""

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

    /// How many words the body on screen holds, or nil when there is no article.
    ///
    /// **Set in the same main-actor turn as the body it counts**, by `open(_:)`,
    /// `show(extracted:)` and `extract(using:)` — the three places `bodyHTML`
    /// changes. That is what makes it impossible for this to describe a document
    /// other than the one on screen, and why it needs no key of its own.
    ///
    /// The scan behind it is linear in the whole feed-supplied body, which
    /// arrives with no size cap: 57 ms for a heavy long-form article and a few
    /// hundred for one carrying inline base64 images. So it runs off the main
    /// actor — see `prepare(_:title:)` — and each of those three callers waits for
    /// it before publishing the new body.
    private(set) var wordCount: Int?

    /// The reading estimate for the body on screen, or nil before an article is
    /// loaded.
    ///
    /// Cheap enough to call from `body`, which matters: the progress meter's
    /// per-frame writes to `scrollProgress` re-run the reader's `body`, so this
    /// is reached once per animation frame while a finger is moving. It is an
    /// integer division over a count already taken; the scan that count came
    /// from happened once, off-actor, when the body was set.
    ///
    /// `speed` is a parameter rather than state because words-per-minute lives
    /// in `AppSettings`, which this model has no handle on — and a change to it
    /// does not need one, since it costs nothing to re-derive.
    ///
    /// `includingImageText` is the Settings toggle, passed for the same reason
    /// `speed` is — and so switching it off drops the image words at once,
    /// rather than leaving a count the user just turned off on screen.
    func estimate(speed: Int, includingImageText: Bool = true) -> ReadingEstimate? {
        wordCount.map { text in
            let images = includingImageText ? imageWordCount ?? 0 : 0
            return ReadingEstimate(words: text + images, speed: speed)
        }
    }

    // MARK: - Words in images

    /// How many words were recognised in the body's images, or nil when none
    /// were, none have been yet, or the body isn't one worth reading (#118).
    ///
    /// **Arrives after the body, not with it.** `wordCount` is taken before an
    /// article is shown, because it is cheap. This needs a download and a Vision
    /// pass per image, which is seconds rather than milliseconds, and holding
    /// the reader blank for that would be worse than the estimate changing. The
    /// header picks the new number up in place; see `ReaderDocument.statsScript`.
    private(set) var imageWordCount: Int?

    /// The body `imageWordCount` was counted, or is being counted, for, so the
    /// same body is never read twice in a row — reopening an article rebuilds
    /// the web view and calls `open(_:)` again with nothing changed.
    private var imageTextDocumentID: String?
    private var imageTextTask: Task<Void, Never>?

    /// Starts reading the text in the current body's images, if it is the kind
    /// of body that has any worth reading.
    ///
    /// Called wherever `wordCount` is set, since it needs that count, and by the
    /// reader when the Settings toggle turns on. A count for a body that is no
    /// longer on screen is dropped when it lands.
    func refreshImageText() {
        guard let imageText, countsImageText(), let current = article, let words = wordCount else {
            imageTextTask?.cancel()
            imageTextTask = nil
            imageTextDocumentID = nil
            imageWordCount = nil
            return
        }

        let documentID = documentID
        guard imageTextDocumentID != documentID else { return }
        imageTextTask?.cancel()
        imageTextDocumentID = documentID
        imageWordCount = nil

        let html = bodyHTML
        let baseURL = current.url
        imageTextTask = Task { [weak self] in
            // Off the main actor for the reason `prepare(_:title:)` is: a body
            // with few words can still be megabytes of inline base64 image,
            // and the pattern walks all of it.
            let images = await Task.detached(priority: .utility) {
                ComicImages.candidates(in: html, textWords: words, baseURL: baseURL)
            }.value
            guard !images.isEmpty, !Task.isCancelled else { return }
            let found = await imageText.wordCount(in: images)
            guard !Task.isCancelled, let self, self.documentID == documentID else { return }
            self.imageWordCount = found > 0 ? found : nil
        }
    }

    /// Readies one body for the screen — its hover text folded in, then its
    /// words counted — without blocking the main actor.
    ///
    /// Counted *after* the notes go in, so a comic's hover text counts toward
    /// its read time: it is words the reader reads.
    ///
    /// `Task.detached` rather than a `nonisolated` async method: this module
    /// builds with approachable concurrency, under which a nonisolated async
    /// function runs on its *caller's* executor — so from here it would run the
    /// scan on the main actor, which is the whole thing being avoided.
    private static func prepare(_ html: String, title: String) async -> (body: String, words: Int) {
        await Task.detached(priority: .userInitiated) {
            let body = ImageNotes.annotated(html, articleTitle: title)
            return (body, ReadingEstimate.wordCount(of: body))
        }.value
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
            await show(extracted: false)
        } else if hasExtraction {
            await show(extracted: true)
        } else {
            await extract(using: extractor.defaultSource)
        }
    }

    /// Swaps which of the two bodies is on screen.
    ///
    /// The count is taken before the swap for the reason `open(_:)` gives: the
    /// byline is part of the document, so counting afterwards would cost a
    /// second reload of a body that has just been loaded.
    private func show(extracted: Bool) async {
        guard let current = article else { return }
        let prepared = await Self.prepare(
            extracted ? current.extractedHTML ?? "" : current.contentHTML,
            title: current.title
        )
        // A long body can be counted for longer than it takes the reader to move
        // on to another article.
        guard article?.id == current.id else { return }
        bodyHTML = prepared.body
        wordCount = prepared.words
        isShowingExtracted = extracted
        extractionFailure = nil
        refreshImageText()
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
            let refreshed = try await articles.article(id: current.id) ?? current
            let prepared = await Self.prepare(
                refreshed.extractedHTML ?? refreshed.contentHTML,
                title: refreshed.title
            )
            guard article?.id == current.id else { return }
            article = refreshed
            bodyHTML = prepared.body
            wordCount = prepared.words
            isShowingExtracted = true
            refreshImageText()
        } catch {
            guard article?.id == current.id else { return }
            extractionFailure = error.localizedDescription
        }
    }

    /// The bottom bar's read/unread dot. Same queue as everything else, so
    /// marking an article unread in the reader survives the next sync.
    ///
    /// Re-reading the snapshot here leaves `wordCount` alone deliberately: read
    /// state is the only thing that changed, and re-counting an unchanged body
    /// would put a scan on the path of a button tap.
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
