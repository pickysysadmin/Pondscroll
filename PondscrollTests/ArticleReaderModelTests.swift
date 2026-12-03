//
//  ArticleReaderModelTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Pane 3's model. Two things are worth pinning: that opening an article marks
/// it read *through the queue*, and that "next" walks the ordering Pane 2 is
/// showing rather than anything it fetched for itself.
@Suite("Pane 3 reader model")
@MainActor
struct ArticleReaderModelTests {

    private struct Harness {
        let store: SwiftDataStore
        let queue: PendingOperationQueue
        let extractor: FakeFullTextExtractor
        let model: ArticleReaderModel
    }

    private func harness() throws -> Harness {
        let store = try makeTestStore()
        let queue = PendingOperationQueue(articles: store, operations: store)
        // The real extractor drives a `WKWebView` for its local case, which this
        // target cannot run at all — see `FakeFullTextExtractor`.
        let extractor = FakeFullTextExtractor()
        return Harness(
            store: store,
            queue: queue,
            extractor: extractor,
            model: ArticleReaderModel(articles: store, queue: queue, extractor: extractor)
        )
    }

    @discardableResult
    private func seed(
        _ store: SwiftDataStore,
        _ number: Int64,
        published: Date = TestDate.reference,
        isRead: Bool = false,
        body: String = "<p>body</p>"
    ) async throws -> String {
        let id = Sample.itemID(number)
        try await store.upsert([
            Sample.item(
                id: id,
                feedID: "feed/2",
                title: "Title \(number)",
                published: published,
                crawled: published,
                body: body,
                isRead: isRead
            )
        ])
        return id
    }

    // MARK: - Marking read on open

    @Test("Opening an unread article marks it read and queues the push")
    func openMarksReadThroughTheQueue() async throws {
        // The queue, never `ArticleStore.setRead`: a local write with no queued
        // push is reverted by the next sync's read-by-absence pass.
        let harness = try harness()
        let id = try await seed(harness.store, 1)

        await harness.model.open(id)

        #expect(harness.model.article?.id == id)
        #expect(harness.model.article?.isRead == true)
        #expect(try await harness.store.article(id: id)?.isRead == true)

        let pending = try await harness.store.pendingOperations()
        #expect(pending.count == 1)
        #expect(pending.first?.kind == .markRead)
        #expect(pending.first?.targetID == id)
    }

    @Test("Opening an article that is already read queues nothing")
    func openOfReadArticleQueuesNothing() async throws {
        // Re-opening from the sticky row would otherwise enqueue a push per
        // visit, and the drain would send a stream of no-ops.
        let harness = try harness()
        let id = try await seed(harness.store, 1, isRead: true)

        await harness.model.open(id)

        #expect(harness.model.article?.isRead == true)
        #expect(try await harness.store.pendingOperations().isEmpty)
    }

    @Test("An article missing from the cache reports a failure rather than a blank reader")
    func missingArticleFails() async throws {
        let harness = try harness()

        await harness.model.open(Sample.itemID(99))

        #expect(harness.model.article == nil)
        #expect(harness.model.failure != nil)
    }

    @Test("The read toggle goes through the queue too")
    func toggleReadQueuesTheChange() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleRead()

        #expect(harness.model.article?.isRead == false)
        #expect(try await harness.store.article(id: id)?.isRead == false)
        let kinds = try await harness.store.pendingOperations().map(\.kind)
        // Coalesced on `targetID`, so the mark-read from opening is replaced.
        #expect(kinds == [.markUnread])
    }

    // MARK: - Hover text

    @Test("The body on screen carries each image's hover text, and counts it")
    func bodyCarriesHoverText() async throws {
        // xkcd's shape: the joke is the image's `title` (#119).
        let harness = try harness()
        let body = #"<img src="https://imgs.example.com/c.png" title="four extra words here" alt="Comic">"#
        let id = try await seed(harness.store, 1, body: body)

        await harness.model.open(id)

        #expect(harness.model.bodyHTML.contains(ImageNotes.markup(for: "four extra words here")))
        #expect(harness.model.wordCount == ReadingEstimate.wordCount(of: harness.model.bodyHTML))
        #expect(harness.model.wordCount ?? 0 >= 4)
    }

    // MARK: - Full text

    private func seedWithURL(_ store: SwiftDataStore, _ number: Int64) async throws -> String {
        let id = Sample.itemID(number)
        try await store.upsert([
            Sample.item(
                id: id,
                url: "https://example.com/article/\(number)",
                body: "<p>the feed's short stub</p>"
            )
        ])
        return id
    }

    @Test("Tapping full text with nothing cached runs the on-device extractor")
    func firstTapExtractsLocally() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        #expect(!harness.model.isShowingExtracted)
        await harness.model.toggleFullText()

        #expect(harness.extractor.calls.map(\.source) == [.local])
        #expect(harness.model.isShowingExtracted)
        #expect(harness.model.bodyHTML == "<p>extracted</p>")
    }

    /// Which extractor a plain tap runs is Settings' choice, resolved by
    /// `FullTextExtractor.defaultSource`. The reader asks for it rather than
    /// assuming on-device.
    @Test("A tap runs the default extractor, not always the on-device one")
    func firstTapRunsTheDefaultSource() async throws {
        let harness = try harness()
        harness.extractor.availableSources = [.local, .remote(.mercury)]
        harness.extractor.defaultSource = .remote(.mercury)
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleFullText()

        #expect(harness.extractor.calls.map(\.source) == [.remote(.mercury)])
        #expect(harness.model.isShowingExtracted)
    }

    /// The result has to reach the cache, not just the view model — that is what
    /// survives closing the reader.
    @Test("An extraction is written through the store")
    func extractionIsCached() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)
        await harness.model.extract(using: .local)

        let stored = try await harness.store.article(id: id)
        #expect(stored?.extractedHTML == "<p>extracted</p>")
        #expect(harness.model.article?.extractedHTML == "<p>extracted</p>")
    }

    /// Chunk 6 made `ArticleWebView` reload on `documentID` and never on the
    /// HTML string, so the toggle only reloads if it moves this value.
    @Test("The document id differs between the original and the extraction")
    func documentIDFlips() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        let original = harness.model.documentID
        await harness.model.extract(using: .local)
        let extracted = harness.model.documentID

        #expect(original != extracted)
        #expect(original.hasPrefix(id))
        #expect(extracted.hasPrefix(id))
    }

    @Test("Tapping again goes back to the feed's own content, and back once more")
    func togglesBothWays() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)
        await harness.model.extract(using: .local)

        await harness.model.toggleFullText()
        #expect(!harness.model.isShowingExtracted)
        #expect(harness.model.bodyHTML == "<p>the feed's short stub</p>")

        await harness.model.toggleFullText()
        #expect(harness.model.isShowingExtracted)
        // Once cached, toggling back doesn't extract again.
        #expect(harness.extractor.calls.count == 1)
    }

    /// Having extracted an article once, coming back to the stub would be a
    /// regression rather than a choice.
    @Test("Reopening an article that was extracted shows the extraction")
    func reopeningShowsTheExtraction() async throws {
        let harness = try harness()
        let first = try await seedWithURL(harness.store, 1)
        let second = try await seedWithURL(harness.store, 2)

        await harness.model.open(first)
        await harness.model.extract(using: .local)

        await harness.model.open(second)
        #expect(!harness.model.isShowingExtracted)

        await harness.model.open(first)
        #expect(harness.model.isShowingExtracted)
        #expect(harness.extractor.calls.count == 1)
    }

    @Test("A chosen remote service is the one called")
    func remoteSourceIsHonoured() async throws {
        let harness = try harness()
        harness.extractor.availableSources = [.local, .remote(.fiveFilters)]
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        await harness.model.extract(using: .remote(.fiveFilters))
        #expect(harness.extractor.calls.map(\.source) == [.remote(.fiveFilters)])
        #expect(harness.model.availableSources == [.local, .remote(.fiveFilters)])
    }

    /// A failed extraction must leave the original readable — which is why this
    /// sets `extractionFailure` and not `failure`, the one that blanks the
    /// whole screen.
    @Test("A failed extraction leaves the original body showing")
    func failureKeepsTheOriginal() async throws {
        let harness = try harness()
        harness.extractor.result = .failure(ExtractionError.noArticleFound)
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleFullText()

        #expect(harness.model.extractionFailure != nil)
        #expect(harness.model.failure == nil)
        #expect(!harness.model.isShowingExtracted)
        #expect(harness.model.bodyHTML == "<p>the feed's short stub</p>")
    }

    @Test("An article with no link says so rather than calling an extractor")
    func noURLIsRefusedEarly() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)

        await harness.model.toggleFullText()

        #expect(harness.extractor.calls.isEmpty)
        #expect(harness.model.extractionFailure != nil)
    }

    // MARK: - The reading estimate

    /// The count is taken off the main actor and stored beside the body it was
    /// taken from, so every one of these is a case where the byline would
    /// describe a document other than the one on screen if the two came apart.

    @Test("Repeated reads of the estimate agree with a fresh scan")
    func estimateIsStableAcrossReads() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)

        let fresh = ReadingEstimate.of(html: harness.model.bodyHTML, speed: 250)
        // Stands in for the per-frame re-entry from `body`.
        for _ in 0..<5 {
            #expect(harness.model.estimate(speed: 250) == fresh)
        }
    }

    /// The scan runs off the main actor, so the one thing the reader must never
    /// have to wait for it is the article: by the time `open(_:)` returns, the
    /// body and the count that describes it are both in place.
    @Test("An opened article arrives already counted")
    func estimateIsReadyWhenTheArticleIs() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)

        #expect(harness.model.estimate(speed: 250) == nil)
        await harness.model.open(id)

        #expect(harness.model.article != nil)
        #expect(harness.model.estimate(speed: 250) != nil)
    }

    @Test("An article that isn't in the cache has no estimate")
    func estimateIsClearedWhenTheArticleIsMissing() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)
        #expect(harness.model.estimate(speed: 250) != nil)

        await harness.model.open("no-such-article")

        #expect(harness.model.failure != nil)
        #expect(harness.model.estimate(speed: 250) == nil)
    }

    @Test("Switching to the extraction re-counts rather than reusing the stub's estimate")
    func estimateFollowsTheFullTextToggle() async throws {
        let harness = try harness()
        // The default fake extraction is *shorter* than the stub, which would
        // pass a broken count by accident.
        harness.extractor.result = .success(
            ExtractedArticle(
                html: String(repeating: "<p>a paragraph of the real article</p>", count: 20),
                title: "Extracted",
                byline: "Someone"
            )
        )
        let id = try await seedWithURL(harness.store, 1)
        await harness.model.open(id)

        let stub = try #require(harness.model.estimate(speed: 250))
        await harness.model.extract(using: .local)
        let extracted = try #require(harness.model.estimate(speed: 250))

        #expect(extracted == ReadingEstimate.of(html: harness.model.bodyHTML, speed: 250))
        #expect(extracted.words > stub.words)

        // And back — the original's count must not stay stuck on the longer one.
        await harness.model.toggleFullText()
        #expect(harness.model.estimate(speed: 250) == stub)
    }

    @Test("Moving to another article re-counts")
    func estimateFollowsTheArticle() async throws {
        let harness = try harness()
        let first = try await seed(harness.store, 1)
        try await harness.store.upsert([
            Sample.item(id: Sample.itemID(2), body: "<p>a rather longer body than the other one</p>")
        ])

        await harness.model.open(first)
        let one = try #require(harness.model.estimate(speed: 250))
        await harness.model.open(Sample.itemID(2))
        let two = try #require(harness.model.estimate(speed: 250))

        #expect(two.words > one.words)
        #expect(two == ReadingEstimate.of(html: harness.model.bodyHTML, speed: 250))
    }

    /// Words-per-minute is a setting the reader can change without the document
    /// changing, which is why it is a parameter rather than part of what is
    /// stored: the same count answers every rate, with no second scan.
    @Test("Changing the reading speed re-derives without re-counting")
    func estimateFollowsTheSpeed() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        try await harness.store.upsert([
            Sample.item(id: id, body: String(repeating: "<p>word word word</p>", count: 400))
        ])
        await harness.model.open(id)

        let slow = try #require(harness.model.estimate(speed: 100))
        let fast = try #require(harness.model.estimate(speed: 500))

        #expect(slow.words == fast.words)
        #expect(slow.minutes > fast.minutes)
        #expect(fast == ReadingEstimate.of(html: harness.model.bodyHTML, speed: 500))
    }

    // MARK: - Reading progress

    /// `nil` is what the meter hides on, and the two ways a document says
    /// "there is no progress to draw" both have to land there.
    @Test("Nothing to scroll draws no meter")
    func unscrollableDocumentsClearTheMeter() throws {
        let model = try harness().model
        // Nothing measured yet.
        #expect(model.scrollProgress == nil)

        model.reportScrollProgress(0.5)
        #expect(model.scrollProgress == 0.5)

        // The script's sentinel for a document shorter than the viewport.
        model.reportScrollProgress(-1)
        #expect(model.scrollProgress == nil)

        model.reportScrollProgress(0.5)
        model.reportScrollProgress(nil)
        #expect(model.scrollProgress == nil)
    }

    /// The value arrives from JavaScript running against a feed's own HTML, and
    /// a view multiplies a width by it. The script clamps; this clamps again.
    @Test("The reported fraction is clamped to 0…1")
    func reportedProgressIsClamped() throws {
        let model = try harness().model

        model.reportScrollProgress(1.4)
        #expect(model.scrollProgress == 1)

        model.reportScrollProgress(0)
        #expect(model.scrollProgress == 0)

        model.reportScrollProgress(1)
        #expect(model.scrollProgress == 1)

        // A rubber-band overshoot that escaped the script's own clamp reads as
        // "no meter" rather than as a negative width.
        model.reportScrollProgress(-0.2)
        #expect(model.scrollProgress == nil)

        model.reportScrollProgress(0.5)
        model.reportScrollProgress(.nan)
        #expect(model.scrollProgress == nil)
    }

    // MARK: - Keeping the reader's place

    @Test("Closing the reader writes the position into the cache")
    func flushWritesThePosition() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)

        harness.model.reportScrollProgress(0.35)
        await harness.model.flushScrollProgress()

        #expect(try await harness.store.article(id: id)?.readingProgress == 0.35)
    }

    /// The document reports once per animation frame while a finger is moving.
    /// A save at that rate would be the most expensive thing in the app, so the
    /// live value is held and written at the edges of a reading — and a flush
    /// with nothing new to say must not write at all.
    @Test("Reporting a position doesn't write, and an unchanged flush doesn't write twice")
    func flushIsTheOnlyWriter() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        await harness.model.open(id)

        harness.model.reportScrollProgress(0.2)
        #expect(try await harness.store.article(id: id)?.readingProgress == nil)

        await harness.model.flushScrollProgress()
        #expect(try await harness.store.article(id: id)?.readingProgress == 0.2)

        // Written behind the model's back, so a second flush of the same value
        // is visible as a write if it happens.
        try await harness.store.setReadingProgress(0.9, id: id)
        await harness.model.flushScrollProgress()
        #expect(try await harness.store.article(id: id)?.readingProgress == 0.9)
    }

    /// `nil` means "nothing measured" — a document still loading, or one shorter
    /// than the viewport. Neither is evidence that the reader went back to the
    /// top, and treating it as such would throw away the position on every open.
    @Test("An unmeasured document doesn't clear the stored position")
    func nilProgressDoesNotClearTheStoredPosition() async throws {
        let harness = try harness()
        let id = try await seed(harness.store, 1)
        try await harness.store.setReadingProgress(0.5, id: id)

        await harness.model.open(id)
        harness.model.reportScrollProgress(nil)
        await harness.model.flushScrollProgress()

        #expect(try await harness.store.article(id: id)?.readingProgress == 0.5)
    }

    @Test("Opening an article offers its stored position to the web view")
    func openOffersTheStoredPosition() async throws {
        let harness = try harness()
        let first = try await seed(harness.store, 1)
        let second = try await seed(harness.store, 2)
        try await harness.store.setReadingProgress(0.75, id: first)

        await harness.model.open(first)
        #expect(harness.model.restoreProgress == 0.75)

        // An article never opened starts at the top rather than at wherever the
        // last one was.
        await harness.model.open(second)
        #expect(harness.model.restoreProgress == nil)
    }

    /// `open(_:)` saves the position of the article being left, so a switch
    /// that never passes through the reader disappearing still can't lose it.
    /// None does since the next-article button went (#14); this keeps it so.
    @Test("Moving to another article saves the position of the one being left")
    func openFlushesTheOutgoingArticle() async throws {
        let harness = try harness()
        let first = try await seed(harness.store, 1)
        let second = try await seed(harness.store, 2)

        await harness.model.open(first)
        harness.model.reportScrollProgress(0.8)
        await harness.model.open(second)

        #expect(try await harness.store.article(id: first)?.readingProgress == 0.8)
        // And the outgoing article's position must not land on the incoming one.
        #expect(try await harness.store.article(id: second)?.readingProgress == nil)
    }

    /// The fraction was measured against the body being replaced. Restoring it
    /// into the other one would scroll the reader somewhere they have never been.
    @Test("Switching between the original and the extraction cancels the restore")
    func togglingTheBodyCancelsTheRestore() async throws {
        let harness = try harness()
        let id = try await seedWithURL(harness.store, 1)
        try await harness.store.setReadingProgress(0.6, id: id)

        await harness.model.open(id)
        #expect(harness.model.restoreProgress == 0.6)

        await harness.model.toggleFullText()
        #expect(harness.model.isShowingExtracted)
        #expect(harness.model.restoreProgress == nil)
    }
}
