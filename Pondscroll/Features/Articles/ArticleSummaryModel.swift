//
//  ArticleSummaryModel.swift
//  Pondscroll
//

import Foundation

/// The summarize control's state, and the only place a summary is generated or
/// cached.
///
/// One instance for the whole app, built in `AppEnvironment` beside the reader
/// model it shadows — Pane 3 is a single screen that changes which article it
/// points at, and so is this.
///
/// **No `@Query`.** The cached summary arrives on the `ArticleSnapshot` the
/// reader already fetched, and is written back through
/// `ArticleStore.setAISummary(_:id:)`.
@MainActor
@Observable
final class ArticleSummaryModel {

    enum Phase: Equatable {
        case idle
        case streaming
        case finished
        case failed(String)
    }

    private let articles: any ArticleStore
    private let summarizer: any ArticleSummarizing
    /// Private Cloud Compute (#76), or nil in a build without Apple's
    /// entitlement. **Reach it only through `permittedCloud`**, which is where
    /// the reader's choice in Settings is checked.
    private let cloudSummarizer: (any ArticleSummarizing)?
    private let settings: AppSettings
    /// Turns the body on screen into the text the model is given. A parameter
    /// only so a test can hold one scan open and race another article past it;
    /// the app always gets `plainText(title:html:)`.
    private let plainText: @Sendable (_ title: String, _ html: String) async -> String

    /// Re-read on every `prepare`, not cached at launch: `modelNotReady`
    /// resolves on its own, and Apple Intelligence can be switched off in
    /// System Settings while Pondscroll is open beside it.
    private(set) var availability: SummaryAvailability = .unknown
    private(set) var phase: Phase = .idle
    /// What the sheet shows. The cached summary on open, then each cumulative
    /// snapshot as the model writes a new one.
    private(set) var summary = ""
    /// Which model wrote `summary`, or is writing it. The sheet says so.
    private(set) var engine: SummaryEngine = .onDevice
    /// Nil until the pre-check has run, which needs the model and is therefore
    /// nil forever on a device that hasn't got one.
    private var deviceCheck: SummaryLengthCheck?
    /// Nil as well while Private Cloud Compute is off or unavailable.
    private var cloudCheck: SummaryLengthCheck?
    private var cloudAvailability: SummaryAvailability = .unknown
    /// True while `summary` is the one that came out of the cache rather than
    /// one generated this session.
    private(set) var isCached = false

    private(set) var articleID: String?
    private var text = ""
    /// Same guard as the reader's and the list's: the scan and `measure` are
    /// both async, and closing one article and opening another can outrun
    /// either.
    private var prepareToken = 0
    private var generation: Task<Void, Never>?

    init(
        articles: any ArticleStore,
        summarizer: any ArticleSummarizing,
        cloudSummarizer: (any ArticleSummarizing)? = nil,
        settings: AppSettings,
        plainText: @escaping @Sendable (_ title: String, _ html: String) async -> String
            = ArticleSummaryModel.plainText(title:html:)
    ) {
        self.articles = articles
        self.summarizer = summarizer
        self.cloudSummarizer = cloudSummarizer
        self.settings = settings
        self.plainText = plainText
    }

    // MARK: - Which model

    /// Private Cloud Compute, while the reader allows it (#76).
    ///
    /// Read at each use and never remembered, so turning it off in Settings
    /// takes effect on the article already open. With it off the summarizer
    /// isn't touched at all, not even to ask whether it's available, because
    /// asking already contacts Apple.
    private var permittedCloud: (any ArticleSummarizing)? {
        settings.summaryPreference.allowsCloud ? cloudSummarizer : nil
    }

    /// The models to try with this article, in order. Empty when none will do.
    private var route: [SummaryEngine] {
        let device: [SummaryEngine] =
            availability.isAvailable && deviceCheck?.fits != false ? [.onDevice] : []
        let cloud: [SummaryEngine] =
            permittedCloud != nil && cloudAvailability.isAvailable && cloudCheck?.fits == true
                ? [.privateCloud] : []
        switch settings.summaryPreference {
        case .onDeviceOnly: return device
        case .cloudForLongArticles: return device + cloud
        case .cloudFirst: return cloud + device
        }
    }

    /// Whether the next model on the route gets the article after this failure.
    ///
    /// On-device hands over only an article that turned out too long, so a short
    /// one never leaves the device in that mode. Private Cloud Compute hands
    /// over only when it couldn't be used at all.
    private static func hands(_ error: SummarizationError, onFrom engine: SummaryEngine) -> Bool {
        switch engine {
        case .onDevice: error == .articleTooLong
        case .privateCloud: error.isCloudOutage
        }
    }

    /// The check that decides the verdict: the larger window's, where there is one.
    var lengthCheck: SummaryLengthCheck? {
        guard permittedCloud != nil, cloudAvailability.isAvailable else { return deviceCheck }
        return cloudCheck ?? deviceCheck
    }

    /// Whether anything on this device can summarize under the current setting.
    private var canSummarize: Bool {
        if availability.isAvailable { return true }
        // Not for long articles only: with the on-device model missing, every
        // article would go to Apple, which isn't what that choice says.
        return settings.summaryPreference == .cloudFirst
            && permittedCloud != nil && cloudAvailability.isAvailable
    }

    private func refreshAvailability() {
        availability = summarizer.availability
        cloudAvailability = permittedCloud?.availability ?? .unknown
    }

    // MARK: - What the bar shows

    /// Whether the bottom bar draws the control at all.
    ///
    /// The plan is explicit that an unavailable model hides the button rather
    /// than showing a dead one, so the bar has two shapes: five controls where
    /// Apple Intelligence is available and four where it isn't.
    var isButtonVisible: Bool { canSummarize }

    var isTooLong: Bool { lengthCheck != nil && canSummarize && route.isEmpty }

    var hasSummary: Bool { !summary.isEmpty }

    /// Greyed out with nothing to show and no way to make one.
    ///
    /// A cached summary keeps the button live even on an article that is now
    /// too long to regenerate — refusing to show work already done would be a
    /// strange kind of correctness.
    var isButtonDisabled: Bool {
        if phase == .streaming { return true }
        if hasSummary { return false }
        return text.isEmpty || isTooLong
    }

    /// The line the reader shows above the bar when the greyed-out button is
    /// tapped.
    ///
    /// The plan asks for the button to *state why* rather than looking broken.
    /// It used to sit above the bar for as long as the article was open; Issue
    /// 114 moved it behind a tap, so most long articles, which are only being
    /// read, show nothing. It exists only on articles that are actually over
    /// the threshold, in the same slot a failed extraction uses.
    var disabledExplanation: String? {
        guard isButtonVisible, isTooLong, !hasSummary else { return nil }
        return lengthCheck?.explanation
    }

    /// Whether the control answers a tap at all.
    ///
    /// Not the opposite of `isButtonDisabled`: a too-long article draws the
    /// button greyed out but still lets it be tapped, because the tap is how
    /// the reader asks for `disabledExplanation`. Streaming, or an article with
    /// no text, has nothing to explain and stays truly disabled.
    var isButtonTappable: Bool {
        !isButtonDisabled || disabledExplanation != nil
    }

    // MARK: - Preparing

    /// Reads the cache, refreshes availability and runs the length pre-check.
    ///
    /// Driven by the reader's `documentID`, so it re-runs when the full-text
    /// toggle changes the body — **the text measured is the text on screen**,
    /// which is the whole reason to key it that way.
    func prepare(article: ArticleSnapshot?, html: String) async {
        prepareToken += 1
        let token = prepareToken
        generation?.cancel()
        generation = nil

        guard let article else {
            reset()
            return
        }

        articleID = article.id
        refreshAvailability()
        summary = article.aiSummary ?? ""
        engine = article.aiSummaryEngine ?? .onDevice
        isCached = article.aiSummary != nil
        phase = isCached ? .finished : .idle
        deviceCheck = nil
        cloudCheck = nil

        // Cleared before anything else can suspend: the previous article's text
        // must not be what a tap mid-scan summarizes, and on a device that
        // can't summarize nothing will replace it.
        text = ""

        // The scan is the expensive half of `prepare`, so a device that can't
        // summarize must not pay for it even off the main actor: the button is
        // hidden there and nothing reads `text`. Same class as #39 and #40, and
        // the third step of #42.
        guard canSummarize else { return }

        // Off the main actor since #90 — a 200 KB extracted body was a 74 ms
        // stall on every open. Like `measure`, it can be outrun by the next
        // article, hence the token check before publishing.
        let scanned = await plainText(article.title, html)
        guard token == prepareToken else { return }
        text = scanned
        guard !text.isEmpty else { return }
        await measure(token: token)
    }

    /// Measures against each model that might be used. Private Cloud Compute's
    /// answer is fetched only where it can matter, and sends no article text.
    private func measure(token: Int) async {
        let text = self.text
        let instructions = settings.aiSystemPrompt
        let device = await summarizer.measure(text: text, instructions: instructions)
        guard token == prepareToken else { return }
        deviceCheck = device

        guard let cloud = permittedCloud, cloudAvailability.isAvailable else { return }
        let check = await cloud.measure(text: text, instructions: instructions)
        guard token == prepareToken else { return }
        cloudCheck = check
    }

    /// Re-checks the open article when the setting changes, which on iPad and
    /// Mac can happen with the reader still on screen. Leaves the summary alone.
    func preferenceChanged(article: ArticleSnapshot?, html: String) async {
        guard let article, article.id == articleID, phase != .streaming else { return }
        prepareToken += 1
        let token = prepareToken
        refreshAvailability()
        cloudCheck = nil
        guard canSummarize else { return }
        if text.isEmpty {
            // Nothing could summarize before, so nothing was scanned.
            let scanned = await plainText(article.title, html)
            guard token == prepareToken else { return }
            text = scanned
        }
        guard !text.isEmpty else { return }
        await measure(token: token)
    }

    /// Builds the summary text without blocking the main actor.
    ///
    /// `Task.detached` for the same reason as `ArticleReaderModel.prepare`:
    /// under approachable concurrency a `nonisolated` async function runs on its
    /// caller's executor, which here is the main actor.
    nonisolated static func plainText(title: String, html: String) async -> String {
        await Task.detached(priority: .userInitiated) {
            ArticlePlainText.forSummary(title: title, html: html)
        }.value
    }

    private func reset() {
        articleID = nil
        text = ""
        summary = ""
        isCached = false
        phase = .idle
        engine = .onDevice
        deviceCheck = nil
        cloudCheck = nil
        refreshAvailability()
    }

    // MARK: - Generating

    /// What the sheet calls when it appears. A cached summary is shown as-is —
    /// the model is expensive and its answer was already paid for.
    func summarizeIfNeeded() async {
        guard !hasSummary else { return }
        await generate()
    }

    /// The sheet's explicit re-run, which discards the cached summary.
    func regenerate() async {
        await generate()
    }

    private func generate() async {
        guard let id = articleID else { return }

        refreshAvailability()
        guard canSummarize else {
            phase = .failed(SummarizationError.unavailable(availability).localizedDescription)
            return
        }
        guard !text.isEmpty else {
            phase = .failed(SummarizationError.emptyArticle.localizedDescription)
            return
        }
        guard !route.isEmpty else {
            phase = .failed(tooLongMessage)
            return
        }

        generation?.cancel()
        phase = .streaming
        summary = ""
        isCached = false

        let instructions = settings.aiSystemPrompt
        let text = self.text
        let task = Task { @MainActor in
            do {
                try await stream(text: text, instructions: instructions, id: id)
                // The reader can move to another article mid-stream.
                guard articleID == id else { return }
                // A cancelled `AsyncThrowingStream` ends its iteration rather
                // than throwing, so without this a summary abandoned halfway
                // would be marked finished and written to the cache as if it
                // were whole.
                try Task.checkCancellation()
                phase = .finished
                // Cached only once it's whole. A cancelled or failed stream
                // would otherwise leave half a summary on disk looking like a
                // finished one.
                try await articles.setAISummary(summary, by: engine, id: id)
            } catch is CancellationError {
                // Closing the sheet mid-stream isn't a failure to report.
            } catch {
                guard articleID == id else { return }
                let mapped = ArticleSummarizer.mapped(error)
                summary = ""
                phase = .failed(
                    mapped == .articleTooLong ? tooLongMessage : mapped.localizedDescription
                )
            }
        }
        generation = task
        await task.value
    }

    private var tooLongMessage: String {
        lengthCheck?.explanation ?? SummarizationError.articleTooLong.localizedDescription
    }

    /// Streams from the first model on the route, and from the next one when the
    /// first fails in a way the setting says to hand over.
    ///
    /// The route is read again before each try, so a setting changed meanwhile
    /// counts: nothing is sent to Apple after the reader turned that off.
    private func stream(text: String, instructions: String, id: String) async throws {
        var tried: Set<SummaryEngine> = []
        var failure: SummarizationError?
        while let next = route.first(where: { !tried.contains($0) }) {
            guard let model = next == .onDevice ? summarizer : permittedCloud else { break }
            tried.insert(next)
            engine = next
            summary = ""
            do {
                for try await snapshot in model.summarize(text: text, instructions: instructions) {
                    guard articleID == id else { return }
                    summary = snapshot
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                guard articleID == id else { return }
                let mapped = PrivateCloudSummarizer.mapped(error)
                if mapped == .articleTooLong { markTooLong(for: next) }
                guard Self.hands(mapped, onFrom: next) else { throw mapped }
                failure = mapped
            }
        }
        throw failure ?? .articleTooLong
    }

    /// The pre-check said it fitted and the model disagreed. Believe the model:
    /// the button greys from here, rather than inviting the user to fail again.
    private func markTooLong(for engine: SummaryEngine) {
        func over(_ check: SummaryLengthCheck?) -> SummaryLengthCheck? {
            guard var check else { return nil }
            check.tokens = check.budget + 1
            return check
        }
        switch engine {
        case .onDevice: deviceCheck = over(deviceCheck)
        case .privateCloud: cloudCheck = over(cloudCheck)
        }
    }

    /// Stops a stream the user has walked away from. The partial text is left
    /// on screen; it just stops growing and is never cached.
    func cancel() {
        generation?.cancel()
        generation = nil
        if phase == .streaming { phase = hasSummary ? .finished : .idle }
    }
}
