//
//  ArticleReaderView.swift
//  Pondscroll
//

import SwiftUI

/// Pane 3 — the reader.
///
/// Two things: the article in a `WKWebView`, and a floating glass bar in a
/// `.safeAreaInset(edge: .bottom)` — the same shape as Pane 2's, because
/// `ToolbarItemPlacement.bottomBar` behaves differently on each of the three
/// platforms and the inset is one code path.
///
/// **The title block is part of the document, not a native header above it.**
/// It was native once, for accessibility; it scrolls now because it is the
/// article's own text and reading space on an iPhone is worth more than a
/// permanently pinned byline. Nothing tracks scroll offset to achieve that —
/// see `ReaderDocument.Header`, which also covers why the web view's DOM is the
/// better home for it than a SwiftUI `Text` was.
///
/// The toolbar stays pinned, so closing the article and changing its text size
/// never need a scroll back to the top.
///
/// Nothing here reads a `ModelContext`, and every read-state change goes through
/// `PendingOperationQueue` by way of `ArticleReaderModel`.
struct ArticleReaderView: View {

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    let articleID: String
    /// The detail column's stack, owned by `RootView`. The X button and
    /// swipe-back pop it, and `RootView` empties it on a scope change.
    @Binding var path: [String]

    @State private var isShowingTypography = false
    @State private var isShowingSummary = false
    /// Set by a tap on the greyed-out summarize button, cleared when its
    /// explanation dismisses itself. A fresh value per tap, not a `Bool`: a
    /// second tap while it is up restarts the countdown, because the view is
    /// keyed on it.
    @State private var summaryNoticeID: UUID?
    /// The `articleID` this view has finished `open(_:)` for, since it last
    /// appeared. See `article`.
    @State private var openedID: String?

    private var model: ArticleReaderModel { environment.reader }

    /// The article to draw, or nil until `open(_:)` has finished for the one
    /// this view was asked for (#117).
    ///
    /// **Not `model.article` directly.** The model is app-scoped, so when the
    /// reader is pushed it still holds the article last open, and `.task` only
    /// calls `open(_:)` after the first render. Drawing that article built a
    /// web view for it, loaded it, images included, and threw it away a few
    /// hundred milliseconds later when `open(_:)` moved on — and on iPad, where
    /// Pane 3 is already on screen, could flash it.
    ///
    /// Keyed on this view's own state rather than only on the id, because
    /// reopening the *same* article is stale too: `restoreProgress` is still
    /// the position from the last open, not where the reader just left it, and
    /// the web view reads it once, when it loads.
    private var article: ArticleSnapshot? {
        guard openedID == articleID, let article = model.article, article.id == articleID else {
            return nil
        }
        return article
    }
    private var settings: AppSettings { environment.settings }
    private var summary: ArticleSummaryModel { environment.summary }

    var body: some View {
        articleBody(for: article)
        .background(Palette.background)
        #if os(iOS)
        // Hiding the back button below takes the left-edge swipe with it. This
        // hands it back; the plan asks for both.
        .background(InteractivePopGestureEnabler().frame(width: 0, height: 0))
        #endif
        .navigationTitle(sourceName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // The X replaces the system back button rather than sitting beside it.
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Close article")
                .accessibilityIdentifier("reader.close")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isShowingTypography = true
                } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Text options")
                .accessibilityIdentifier("reader.typography")
                .popover(isPresented: $isShowingTypography) {
                    typographyControls
                        // Without this an iPhone adapts the popover into a
                        // sheet, which covers the body it is restyling.
                        .presentationCompactAdaptation(.popover)
                }
            }
        }
        // Overlay first, inset second. The other order paints the empty state
        // over the bar and takes it out of the accessibility tree — the defect
        // Chunk 5 found in Pane 2.
        .overlay {
            // Gated like `article`: until this view's open finishes, the
            // failure is the last article's, if it is anyone's.
            if openedID == articleID, let failure = model.failure {
                ContentUnavailableView(
                    "Couldn't open that article",
                    systemImage: "exclamationmark.triangle",
                    description: Text(failure)
                )
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Spacing.small) {
                // Above the bar rather than over the body: a failed extraction
                // leaves the original perfectly readable, so it must not cover
                // it. `failure` is the other thing — that one blanks the screen.
                if article != nil, let message = model.extractionFailure {
                    barMessage(message, identifier: "reader.fullText.error")
                }
                // The greyed-out summarize button's explanation, shown only
                // when that button is tapped and gone again on its own (Issue
                // 114). On permanently, it sat over the body of every long
                // article, and most of those are only being read. Re-checked
                // here as well as at the tap, because the full-text toggle
                // can bring the article under the threshold while it is up.
                if let noticeID = summaryNoticeID,
                   let message = summary.disabledExplanation {
                    DismissingBarMessage(
                        text: message,
                        duration: 6,
                        identifier: "reader.summarize.unavailable",
                        onDismiss: dismissSummaryNotice
                    )
                    .id(noticeID)
                    .transition(.opacity)
                }
                bottomBar
            }
        }
        // Under the pinned toolbar and above the document, which is where Issue
        // 31's screenshot puts it. An inset rather than an overlay: it takes the
        // meter's own 3pt from the body instead of covering the first 3pt of it,
        // and it is the one construction that behaves the same on all three
        // platforms — the argument this file's header makes for the bottom bar.
        //
        // `spacing: 0` because the default is the system's, which would leave a
        // gap under the toolbar in the placements that draw nothing here.
        .safeAreaInset(edge: .top, spacing: 0) {
            topProgressMeter
        }
        .sheet(isPresented: $isShowingSummary) {
            ArticleSummarySheet()
                // Same reason `RootView` repeats it: a sheet is hosted
                // separately, and `preferredColorScheme` is a preference that
                // travels up to its host rather than down the view tree.
                .preferredColorScheme(settings.theme.colorScheme)
        }
        .task(id: articleID) {
            // An explanation belongs to the article it was asked about.
            summaryNoticeID = nil
            await model.open(articleID)
            // Not when a newer article has taken over: its own task sets this.
            if !Task.isCancelled { openedID = articleID }
            // Marking read on open changes Pane 1's counts, and Pane 1 is on
            // screen beside the reader on iPad and Mac.
            await environment.sidebar.load()
        }
        // Keyed on `documentID`, not on the article: it changes when the
        // full-text toggle changes the body, so the text measured — and the
        // text the model is eventually given — is the text on screen. Empty
        // while `article` is, so the last article isn't prepared on the way in.
        .task(id: article == nil ? "" : model.documentID) {
            await summary.prepare(article: article, html: article == nil ? "" : model.bodyHTML)
        }
        .onChange(of: settings.summaryPreference) {
            Task { await summary.preferenceChanged(article: article, html: model.bodyHTML) }
        }
        // The two moments a reading ends. Closing the article is the obvious
        // one; leaving the foreground is the one Issue 32 was about, because a
        // suspended app is what iOS kills to get its memory back, and a process
        // that has already been killed gets no later chance to write anything.
        //
        // `.inactive` rather than `.background`: iOS passes through it on the
        // way out and macOS never reaches `.background` at all while a window is
        // open. Both land here, and a flush with nothing new to say is not a
        // write — see `flushScrollProgress()`.
        // Turning the setting on reads the article already open, rather than
        // waiting for the next one. Turning it off needs nothing here:
        // `estimate` stops adding the image words at once.
        .onChange(of: settings.countsImageText) {
            model.refreshImageText()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            Task { await model.flushScrollProgress() }
        }
        .onDisappear {
            // `.task` opens again on the next appearance, and until it has,
            // what the model holds is as stale as it is for a new view.
            openedID = nil
            Task { await model.flushScrollProgress() }
        }
    }

    /// The extraction error's above-the-bar message. The summarize explanation
    /// is a `DismissingBarMessage`, which draws the same capsule with its
    /// countdown behind the text.
    private func barMessage(_ text: String, identifier: String) -> some View {
        BarMessageLabel(text: text)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, Spacing.large)
            .accessibilityIdentifier(identifier)
    }

    private func dismissSummaryNotice() {
        withAnimation { summaryNoticeID = nil }
    }

    // MARK: - Header

    /// The title block the document draws for itself.
    ///
    /// The "Untitled" fallback and the escaping both live in `ReaderDocument`,
    /// which is the testable half — this only gathers the strings.
    private func header(for article: ArticleSnapshot) -> ReaderDocument.Header {
        ReaderDocument.Header(
            title: article.title,
            dateLine: dateLine,
            byline: byline,
            url: article.url,
            stats: estimate?.displayText ?? ""
        )
    }

    private var dateLine: String {
        guard let article else { return "" }
        return article.publishedAt.formatted(date: .long, time: .shortened)
    }

    /// The author. The article's length and how long it will take to read
    /// follow it on the same line, but as `Header.stats`, which can change
    /// without reloading the document.
    ///
    /// **The feed's title is deliberately not here.** It is the reader's
    /// `navigationTitle`, pinned at the top of the screen while this line scrolls
    /// away with the header — so it was the one fact on the line that is never
    /// off screen, and the stats are worth more than a second copy of it.
    ///
    /// A join of what is present rather than a format string: FreshRSS leaves
    /// `author` empty for plenty of feeds, and a feed item that is a title and a
    /// link has no words to count.
    private var byline: String {
        article?.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Measured from the same `bodyHTML` the document below is built from — so a
    /// word count in the header costs no extra reload, and the full-text
    /// toggle's longer text is recounted for free.
    ///
    /// The scan itself lives on the model, which runs it off the main actor and
    /// keeps the count beside the body it counted. Nil until an article is
    /// loaded — the reader draws nothing at all then — and a rate change
    /// re-derives from the stored count rather than re-reading the article,
    /// which is what makes this safe to reach from `body`. The progress meter
    /// re-runs `body` once per animation frame. See `ArticleReaderModel.wordCount`.
    private var estimate: ReadingEstimate? {
        model.estimate(
            speed: settings.wordsPerMinute,
            includingImageText: settings.countsImageText
        )
    }

    private var sourceName: String {
        guard let feedID = article?.feedID else { return "" }
        return environment.sidebar.feedsByID[feedID]?.title ?? "Unknown feed"
    }

    // MARK: - Body

    @ViewBuilder
    private func articleBody(for article: ArticleSnapshot?) -> some View {
        if let article {
            let header = header(for: article)
            ArticleWebView(
                // Two values per article: `…|original` and `…|extracted`. That
                // is what makes the full-text toggle reload the body while a
                // font change still only restyles it.
                //
                // The header's identity joins them because the header is baked
                // into the document — see `ReaderDocument.Header.identity`.
                documentID: "\(model.documentID)|\(header.identity)",
                html: ReaderDocument.html(
                    header: header,
                    body: model.bodyHTML,
                    typography: settings.typography,
                    isDark: colorScheme == .dark
                ),
                baseURL: article.url,
                // The stats ride with the style for the same reason: both
                // change on an open document, and neither is worth a reload.
                script: ReaderDocument.styleScript(
                    typography: settings.typography,
                    isDark: colorScheme == .dark
                ) + "\n" + ReaderDocument.statsScript(stats: header.stats),
                // `model`, not `self`: the closure outlives this struct — the
                // coordinator holds it — and the model is app-scoped, built
                // once in `AppEnvironment`.
                onProgress: { [model = self.model] value in
                    model.reportScrollProgress(value)
                },
                initialProgress: model.restoreProgress,
                copyableTitle: article.title
            )
            .accessibilityIdentifier("reader.body")
            #if os(iOS)
            // Under the glass bar, not above it. Until the move to 27 the web
            // view ran under the bottom `safeAreaInset` on its own; since then
            // SwiftUI stops it at the bar's top edge, so the text was cut off
            // there instead of scrolling behind the glass. No layout code
            // changed, so it is the system's behaviour that moved (#84). The
            // web view's scroll view still insets its content by the bar, so
            // the last line scrolls clear of it — checked on the iPhone
            // simulator. iOS only because the Mac was never seen doing either,
            // and AppKit's web view may not apply that inset.
            .ignoresSafeArea(.container, edges: .bottom)
            #endif
        } else {
            Color.clear
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: Spacing.small) {
            Button {
                Task { await toggleRead() }
            } label: {
                Image(systemName: isRead ? "checkmark.circle.fill" : "circle")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(article == nil)
            .foregroundStyle(isRead ? Palette.accent : Palette.secondaryText)
            .accessibilityLabel(isRead ? "Mark as unread" : "Mark as read")
            .accessibilityIdentifier("reader.bar.read")

            Spacer(minLength: 0)

            fullTextButton

            // The bar has two shapes. Four controls where Apple Intelligence
            // is available and three where it isn't — the plan asks for the
            // button to be absent rather than dead, and `Spacer(minLength: 0)`
            // either side means the remaining three redistribute rather than
            // leaving a hole where this was.
            if summary.isButtonVisible {
                Spacer(minLength: 0)
                summarizeButton
            }

            Spacer(minLength: 0)

            shareButton
        }
        .font(.title3)
        .padding(.horizontal, Spacing.large)
        .glassEffect(.regular, in: .capsule)
        .overlay(alignment: .bottom) { progressMeter }
        .padding(.horizontal, Spacing.large)
        .padding(.bottom, Spacing.small)
        // No identifier on this container: one here would overwrite every
        // button's, exactly as it did in Pane 2's bar.
    }

    // MARK: Reading progress

    /// The meter's thickness, shared by both placements so they can't drift
    /// apart — the top one's inset height is this, and the bottom one's strip is
    /// this, and a reader who moves the setting should see the same line move.
    ///
    /// `fileprivate` because the two meters that use it are their own `View`s
    /// now rather than computed properties here — see `TopProgressMeter`.
    fileprivate static let progressMeterHeight: CGFloat = 3

    /// Where the meter is drawn, or that it isn't — Issue 31.
    ///
    /// **`disabled` is a decision taken here and nowhere lower.** The fraction
    /// this reads is also what `flushScrollProgress` saves as the reading
    /// position, so the script has to keep measuring while the meter is off.
    private var progressPlacement: ReadingProgressPlacement {
        settings.progressPlacement
    }

    /// The placement gate only — the fraction itself is read one level down.
    ///
    /// **Nothing here may touch `model.scrollProgress`.** The setting changes
    /// when a reader visits Settings; the fraction changes once per animation
    /// frame while a finger is moving, and reading it at this level would put
    /// that dependency on the whole of `body`. See `TopProgressMeter`.
    @ViewBuilder
    private var topProgressMeter: some View {
        if progressPlacement == .top {
            TopProgressMeter(model: model)
        }
    }

    /// The placement gate only — as with `topProgressMeter`, the per-frame
    /// fraction is read inside `BottomProgressMeter` and not here.
    @ViewBuilder
    private var progressMeter: some View {
        if progressPlacement == .bottom {
            BottomProgressMeter(model: model)
        }
    }

    // MARK: Summarize

    /// Drawn only where a model the reader allows is available —
    /// `isButtonVisible` above is the gate. Greyed out where this article is too
    /// long for it, and then a tap shows the reason above the bar instead of opening
    /// the sheet (Issue 114). `isButtonTappable`, not `isButtonDisabled`, is
    /// what actually disables it.
    private var summarizeButton: some View {
        Button {
            if summary.disabledExplanation != nil {
                withAnimation { summaryNoticeID = UUID() }
            } else {
                isShowingSummary = true
            }
        } label: {
            // One symbol, tinted rather than swapped: the accent colour is how
            // the other bar buttons say "this article already has one".
            Image(systemName: "apple.intelligence")
                .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!summary.isButtonTappable)
        .foregroundStyle(
            summary.isButtonDisabled ? Palette.tertiaryText
                : summary.hasSummary ? Palette.accent : Palette.secondaryText
        )
        .accessibilityLabel(summarizeLabel)
        .accessibilityIdentifier("reader.bar.summarize")
    }

    private var summarizeLabel: String {
        if summary.hasSummary { return "Show summary" }
        if summary.isTooLong { return "Too long to summarize" }
        return "Summarize article"
    }

    // MARK: Full text

    /// Tap runs the extractor Settings has as the default — on-device unless
    /// another one is chosen — or toggles once there's an extraction to toggle
    /// to. Long-press picks a different extractor for this article.
    ///
    /// A plain `Button` with a `.contextMenu`, **not a `Menu` with a
    /// `primaryAction`.** The `Menu` form was tried first and is unusable on the
    /// Mac: AppKit has no long press, a `Menu` there opens only from its
    /// indicator, and `.menuStyle(.button)` inside a 44×44 glass capsule draws
    /// no indicator at all — so the click just re-ran the primary action and
    /// every remote service was unreachable. Verified by driving all three: the
    /// menu opened on both simulators and never on the Mac, for the same code.
    ///
    /// `.contextMenu` is long-press on iOS and right-click on macOS from one
    /// declaration, and it leaves the bar exactly the shape it was.
    ///
    /// The menu is attached only when a remote service is configured: with
    /// nothing to choose between, an empty menu is worse than none.
    private var fullTextButton: some View {
        Button {
            Task { await model.toggleFullText() }
        } label: {
            fullTextLabel
        }
        .buttonStyle(.plain)
        .modifier(FullTextButtonChrome(model: model, article: article))
        .contextMenu {
            if !remoteSources.isEmpty {
                ForEach(model.availableSources) { source in
                    Button {
                        Task { await model.extract(using: source) }
                    } label: {
                        Label(source.displayName, systemImage: source.systemImage)
                    }
                    .accessibilityIdentifier("reader.fullText.\(source.id)")
                }
                if model.isShowingExtracted {
                    Button("Show Original") {
                        Task { await model.toggleFullText() }
                    }
                    .accessibilityIdentifier("reader.fullText.original")
                }
            }
        }
    }

    /// Only the remotes: `.local` is always available and is the primary action,
    /// so it never decides whether a menu is worth showing.
    private var remoteSources: [ExtractionSource] {
        model.availableSources.filter { $0 != .local }
    }

    @ViewBuilder
    private var fullTextLabel: some View {
        Group {
            if model.isExtracting {
                ProgressView()
                    #if os(macOS)
                    .controlSize(.small)
                    #endif
            } else {
                Image(systemName: model.isShowingExtracted ? "doc.plaintext.fill" : "doc.plaintext")
            }
        }
        .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
        .contentShape(.rect)
    }

    /// The state that has to be identical on both shapes of the button, in one
    /// place so they can't drift.
    private struct FullTextButtonChrome: ViewModifier {
        let model: ArticleReaderModel
        /// The view's gated `article`, not `model.article` — see `article`.
        let article: ArticleSnapshot?

        private var isDisabled: Bool {
            article?.url == nil || model.isExtracting
        }

        func body(content: Content) -> some View {
            content
                .disabled(isDisabled)
                .foregroundStyle(
                    isDisabled ? Palette.tertiaryText
                        : model.isShowingExtracted ? Palette.accent : Palette.secondaryText
                )
                .accessibilityLabel(model.isShowingExtracted ? "Show original" : "Full text")
                .accessibilityIdentifier("reader.bar.fullText")
        }
    }

    @ViewBuilder
    private var shareButton: some View {
        // The same `isWebURL` rule the external opener and the document's base
        // URL use. `ShareLink` is the third route the feed-supplied URL takes
        // out of the document, and it reads a `file://` as a file to hand over
        // rather than as a link.
        //
        // The title rides along as the subject, which Mail puts in the
        // subject line, and as a message above the link, for share extensions
        // like Proton Mail's that never ask for a subject (#87). An untitled
        // article sends neither rather than "Untitled".
        if let url = article?.url, ArticleWebView.isWebURL(url) {
            ShareLink(item: url, subject: shareTitle, message: shareTitle) {
                Image(systemName: "square.and.arrow.up")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.secondaryText)
            .accessibilityLabel("Share article")
            .accessibilityIdentifier("reader.bar.share")
        } else {
            // A feed item with no link, or one the app won't act on, has
            // nothing to share. Disabled rather than absent, for the same
            // reason as the full-text button.
            Button {} label: {
                Image(systemName: "square.and.arrow.up")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(true)
            .foregroundStyle(Palette.tertiaryText)
            .accessibilityLabel("Share article")
            .accessibilityIdentifier("reader.bar.share")
        }
    }

    private var shareTitle: Text? {
        guard let title = article?.title, !title.isEmpty else { return nil }
        return Text(verbatim: title)
    }

    // MARK: - Typography controls

    private var typographyControls: some View {
        @Bindable var settings = environment.settings

        return VStack(alignment: .leading, spacing: Spacing.medium) {
            HStack {
                Text("Text Size")
                    .foregroundStyle(Palette.primaryText)
                Spacer(minLength: Spacing.large)
                Button {
                    settings.decreaseFontSize()
                } label: {
                    Image(systemName: "textformat.size.smaller")
                }
                .disabled(!settings.canDecreaseFontSize)
                .accessibilityLabel("Smaller text")
                .accessibilityIdentifier("reader.type.smaller")

                // network-rule: `AppSettings.clamp` bounded it.
                Text("\(Int(settings.fontSize.rounded()))")
                    .monospacedDigit()
                    .frame(minWidth: 28)
                    .foregroundStyle(Palette.secondaryText)
                    // network-rule: `AppSettings.clamp` bounded it.
                    .accessibilityLabel("Text size \(Int(settings.fontSize.rounded()))")
                    .accessibilityIdentifier("reader.type.size")

                Button {
                    settings.increaseFontSize()
                } label: {
                    Image(systemName: "textformat.size.larger")
                }
                .disabled(!settings.canIncreaseFontSize)
                .accessibilityLabel("Larger text")
                .accessibilityIdentifier("reader.type.larger")
            }

            Picker("Font", selection: $settings.fontFamily) {
                ForEach(AppFontFamily.allCases) { family in
                    Text(family.displayName).tag(family)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("reader.type.family")

            Button("Reset to Defaults") {
                settings.reset()
            }
            .disabled(settings.isDefault)
            .accessibilityIdentifier("reader.type.reset")
        }
        .padding(Spacing.large)
        .frame(minWidth: 280)
    }

    // MARK: - Actions

    private var isRead: Bool { article?.isRead ?? false }

    private func close() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    private func toggleRead() async {
        await model.toggleRead()
        await environment.sidebar.load()
    }
}


// MARK: - The meters

/// How far through the article the reader is, drawn full width under the
/// toolbar.
///
/// **Its own `View` so that `scrollProgress` invalidates only this.** The
/// script behind the reader reports a fraction once per `requestAnimationFrame`
/// while a finger is moving; read from a computed property of
/// `ArticleReaderView`, that dependency lands on the enclosing `body` and every
/// frame re-runs the whole thing — which is how Issue 39's per-frame re-scan of
/// the article body happened. Keeping the read down here means anything
/// expensive that later lands in the reader's `body` is out of the frame loop
/// by construction, rather than by remembering.
///
/// **None of the bottom meter's geometry applies.** That one is inset to clear
/// a glass capsule's curve; this is a band across the whole window with no
/// outline to fit inside, so it is a plain leading-aligned fill.
///
/// It carries the same accessibility representation, and the two placements are
/// exclusive — `reader.progress` is on one element or on none.
///
/// **The band is there whether or not there is a fraction to draw (#115).**
/// Only the fill comes and goes. This is the top inset, so a band that appeared
/// and disappeared resized the web view by its 3pt, and resizing a `WKWebView`
/// snaps its scroll offset back inside the content. At the top of an article
/// that becomes a loop: a rubber-band pull reads as "no fraction", the band
/// goes, the web view grows and snaps to 0, which reads as a fraction, the band
/// comes back, and the next frame of the pull starts it again. It ran every
/// frame for as long as the bounce lasted, and pinned the reader to the
/// headline. The first report of a fresh article did the same thing once, just
/// as the reader started to scroll.
private struct TopProgressMeter: View {

    let model: ArticleReaderModel

    var body: some View {
        let progress = model.scrollProgress
        GeometryReader { proxy in
            Palette.accent
                .frame(width: proxy.size.width * (progress ?? 0))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: ArticleReaderView.progressMeterHeight)
        // The inset region sits outside the body's own background, so
        // without this the unfilled part of the track is whatever the window
        // is rather than the page the article is on.
        .background(Palette.background)
        .accessibilityRepresentation {
            // No element at all without a fraction, as before: a meter that
            // reports 0% for a page with nothing to scroll would be wrong.
            if let progress {
                ProgressView(value: progress)
                    .accessibilityLabel("Reading progress")
                    .accessibilityIdentifier("reader.progress")
            }
        }
    }
}

/// How far through the article the reader is, drawn along the bottom inside
/// edge of the glass capsule.
///
/// Its own `View` for the same reason as `TopProgressMeter`.
///
/// The placement this shipped as, and the one that costs no vertical space at
/// all — the bar is already on screen, and this uses 3pt of it that were doing
/// nothing. It stopped being the default in Issue 31 for a reason no amount of
/// geometry fixes: nobody is looking down here while reading.
///
/// **The inset is computed from the capsule, not chosen.** A flat 8pt was the
/// first shape and the ends overran the bubble: this low down the outline is
/// already curving inwards, so a line that clears the sides at the bar's
/// mid-height still pokes out past them here. The inset that fits depends on
/// the corner radius, which is half the bar's height, which moves with Dynamic
/// Type — any literal is right at one text size and wrong at the rest.
/// `halfWidthLost` is that curve solved at the line's own bottom edge, which is
/// the widest point it has to fit.
///
/// Masking the overlay with the bar's `Capsule` also fits, and was tried: it
/// makes the overlay cover the whole bar, and an accessibility element that
/// size shadows every button under it in the tree — the UI test failed on
/// `reader.bar.read` being unreachable. Staying a 3pt strip avoids the problem
/// rather than working around it. Clipping the *bar* is out for a different
/// reason: that puts a clip on a glass effect, which renders from what is
/// behind it.
///
/// Nothing animates: scroll already arrives at frame rate, and an implicit
/// animation on top of that only adds lag between the thumb and the line.
private struct BottomProgressMeter: View {

    let model: ArticleReaderModel

    var body: some View {
        if let progress = model.scrollProgress {
            GeometryReader { proxy in
                let radius = proxy.size.height / 2
                // How far the outline has closed in by the time it reaches the
                // line's bottom edge, from the circle the capsule's end is.
                let dy = max(0, radius - Spacing.tight)
                let halfWidthLost = radius - (radius * radius - dy * dy).squareRoot()
                // A point of daylight, so the line sits *in* the bubble rather
                // than touching its outline.
                let inset = halfWidthLost + 1
                let available = max(0, proxy.size.width - inset * 2)

                Palette.accent
                    .frame(width: available * progress, height: ArticleReaderView.progressMeterHeight)
                    .clipShape(.capsule)
                    .frame(width: available, height: ArticleReaderView.progressMeterHeight, alignment: .leading)
                    // Read out as a progress indicator rather than as a bare
                    // element: where you are in a long article is worth
                    // announcing, and this is decoration to everything else.
                    //
                    // **`.accessibilityRepresentation`, not
                    // `.accessibilityValue` on the drawing itself.** That was
                    // the first shape, and on macOS it produced an `Other` with
                    // the label attached and no value at all — AppKit has no
                    // `AXValue` to put it in. A real `ProgressView` carries the
                    // fraction on both platforms because both map it to a
                    // progress indicator, and none of it is ever drawn.
                    .accessibilityRepresentation {
                        ProgressView(value: progress)
                            .accessibilityLabel("Reading progress")
                            .accessibilityIdentifier("reader.progress")
                    }
                    .padding(.horizontal, inset)
                    .padding(.bottom, Spacing.tight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            // The bar's buttons are underneath: the meter reports, it never
            // takes a tap.
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Above-the-bar messages

/// The text half of an above-the-bar message. Both kinds draw it, so the
/// extraction error and the summarize explanation can't drift apart.
private struct BarMessageLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(Typography.syncStatus)
            .foregroundStyle(Palette.secondaryText)
            // Not `.fixedSize` vertically — see the reader's headline.
            .lineLimit(3)
            .padding(.horizontal, Spacing.medium)
            .padding(.vertical, Spacing.small)
    }
}

/// An above-the-bar message that goes away on its own, and on a tap
/// straight away (Issue 114).
///
/// The capsule fills from the leading edge like a progress bar, so it is
/// clear how long the message has left. With Reduce Motion on there is no
/// fill, and it simply goes when the time is up.
///
/// The countdown is this view's own `.task`, so it is cancelled when the view
/// leaves, whatever the reason. The caller keys it with `.id`, and a new key
/// starts the fill and the countdown again.
private struct DismissingBarMessage: View {
    let text: String
    let duration: TimeInterval
    let identifier: String
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var elapsed: CGFloat = 0

    var body: some View {
        BarMessageLabel(text: text)
            .background(alignment: .leading) {
                if !reduceMotion {
                    Rectangle()
                        .fill(Palette.accent.opacity(0.18))
                        .scaleEffect(x: elapsed, y: 1, anchor: .leading)
                }
            }
            .clipShape(.capsule)
            .glassEffect(.regular, in: .capsule)
            .contentShape(.capsule)
            .onTapGesture(perform: onDismiss)
            .padding(.horizontal, Spacing.large)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Dismisses this message")
            .accessibilityAction(.default, onDismiss)
            .accessibilityIdentifier(identifier)
            .onAppear {
                withAnimation(.linear(duration: duration)) { elapsed = 1 }
            }
            .task {
                do {
                    // network-rule: a constant from the caller, in this file.
                    try await Task.sleep(for: .seconds(duration))
                    onDismiss()
                } catch {
                    // Cancelled: dismissed by a tap, replaced by a new
                    // tap, or the reader moved on. Nothing left to do.
                }
            }
    }
}
