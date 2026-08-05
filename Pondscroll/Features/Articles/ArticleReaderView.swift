//
//  ArticleReaderView.swift
//  Pondscroll
//

import SwiftUI

/// Pane 3 — the reader.
///
/// Header, body and bar are three separate things: a native SwiftUI header, the
/// article body in a `WKWebView`, and a floating glass bar in a
/// `.safeAreaInset(edge: .bottom)` — the same shape as Pane 2's, because
/// `ToolbarItemPlacement.bottomBar` behaves differently on each of the three
/// platforms and the inset is one code path.
///
/// The header is native rather than injected into the document so its text is a
/// real accessibility element on all three platforms. The cost is that it
/// doesn't scroll away with the body.
///
/// Nothing here reads a `ModelContext`, and every read-state change goes through
/// `PendingOperationQueue` by way of `ArticleReaderModel`.
struct ArticleReaderView: View {

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let articleID: String
    /// The detail column's stack, owned by `RootView`. The X button and the
    /// next-article button both write to it; there is no other dismissal.
    @Binding var path: [String]

    @State private var isShowingTypography = false

    private var model: ArticleReaderModel { environment.reader }
    private var settings: ReaderSettings { environment.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            articleBody(for: model.article)
        }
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
            if let failure = model.failure {
                ContentUnavailableView(
                    "Couldn't open that article",
                    systemImage: "exclamationmark.triangle",
                    description: Text(failure)
                )
            }
        }
        .safeAreaInset(edge: .bottom) {
            bottomBar
        }
        .task(id: articleID) {
            await model.open(articleID)
            // Marking read on open changes Pane 1's counts, and Pane 1 is on
            // screen beside the reader on iPad and Mac.
            await environment.sidebar.load()
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Text(dateLine)
                .font(Typography.readerDate)
                .foregroundStyle(Palette.secondaryText)
                .accessibilityLabel(dateLine)
                .accessibilityIdentifier("reader.date")

            Text(model.article.map { $0.title.isEmpty ? "Untitled" : $0.title } ?? "")
                .font(Typography.readerTitle)
                .foregroundStyle(Palette.primaryText)
                // **Not `.fixedSize(horizontal: false, vertical: true)`.** That
                // asks the headline for its ideal height at an unspecified
                // width, which on macOS came back tall enough to inflate the
                // whole reader: the detail column grew past the window, the
                // header slid above the top of it and the bottom bar below it,
                // by a different amount for every article. iOS absorbed it.
                .lineLimit(4)
                .accessibilityIdentifier("reader.title")

            Text(byline)
                .font(Typography.readerByline)
                .foregroundStyle(Palette.secondaryText)
                .accessibilityLabel(byline)
                .accessibilityIdentifier("reader.byline")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
    }

    private var dateLine: String {
        guard let article = model.article else { return "" }
        return article.publishedAt.formatted(date: .long, time: .shortened)
    }

    /// Author and source, or whichever of the two the feed supplied. FreshRSS
    /// leaves `author` empty for plenty of feeds.
    private var byline: String {
        let author = model.article?.author?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let author, !author.isEmpty else { return sourceName }
        return "\(author) · \(sourceName)"
    }

    private var sourceName: String {
        guard let feedID = model.article?.feedID else { return "" }
        return environment.sidebar.feedSnapshots.first { $0.id == feedID }?.title ?? "Unknown feed"
    }

    // MARK: - Body

    @ViewBuilder
    private func articleBody(for article: ArticleSnapshot?) -> some View {
        if let article {
            ArticleWebView(
                // Chunk 8's original/extracted toggle becomes a second value
                // here, which is what makes it reload rather than restyle.
                documentID: article.id,
                html: ReaderDocument.html(
                    body: article.contentHTML,
                    typography: settings.typography,
                    isDark: colorScheme == .dark
                ),
                baseURL: article.url,
                script: ReaderDocument.styleScript(
                    typography: settings.typography,
                    isDark: colorScheme == .dark
                )
            )
            .accessibilityIdentifier("reader.body")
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
            .disabled(model.article == nil)
            .foregroundStyle(isRead ? Palette.accent : Palette.secondaryText)
            .accessibilityLabel(isRead ? "Mark as unread" : "Mark as read")
            .accessibilityIdentifier("reader.bar.read")

            Spacer(minLength: 0)

            // Stubbed: `Article.extractedHTML` exists but the store has no
            // setter for it, and extraction itself is Chunk 8. Shown disabled
            // rather than hidden so the bar doesn't change shape when it lands.
            Button {} label: {
                Image(systemName: "doc.plaintext")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(true)
            .foregroundStyle(Palette.tertiaryText)
            .accessibilityLabel("Full text")
            .accessibilityHint("Available once full-text extraction is built.")
            .accessibilityIdentifier("reader.bar.fullText")

            Spacer(minLength: 0)

            Button {
                showNext()
            } label: {
                Image(systemName: "chevron.forward")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(nextArticleID == nil)
            .foregroundStyle(nextArticleID == nil ? Palette.tertiaryText : Palette.secondaryText)
            .accessibilityLabel("Next article")
            .accessibilityIdentifier("reader.bar.next")

            Spacer(minLength: 0)

            shareButton
        }
        .font(.title3)
        .padding(.horizontal, Spacing.large)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, Spacing.large)
        .padding(.bottom, Spacing.small)
        // No identifier on this container: one here would overwrite every
        // button's, exactly as it did in Pane 2's bar.
    }

    @ViewBuilder
    private var shareButton: some View {
        if let url = model.article?.url {
            ShareLink(item: url) {
                Image(systemName: "square.and.arrow.up")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.secondaryText)
            .accessibilityLabel("Share article")
            .accessibilityIdentifier("reader.bar.share")
        } else {
            // A feed item with no link has nothing to share. Disabled rather
            // than absent, for the same reason as the full-text button.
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

                Text("\(Int(settings.fontSize.rounded()))")
                    .monospacedDigit()
                    .frame(minWidth: 28)
                    .foregroundStyle(Palette.secondaryText)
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
                ForEach(ReaderFontFamily.allCases) { family in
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

    private var isRead: Bool { model.article?.isRead ?? false }

    /// Walks the ordering Pane 2 is showing, not the store.
    private var nextArticleID: String? {
        guard let current = model.article?.id else { return nil }
        return ArticleReaderModel.next(after: current, in: environment.articleList.groups)
    }

    private func close() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    /// Replaces the top of the stack rather than pushing, so the X button always
    /// returns to Pane 2 however many articles were read in a row.
    private func showNext() {
        guard let next = nextArticleID, !path.isEmpty else { return }
        // Every article the reader moves to has to become Pane 2's sticky one,
        // or the sticky row stays pinned to whichever article was opened first
        // and every later one drops out of the list under the Unread filter.
        environment.articleList.open(next)
        path[path.count - 1] = next
    }

    private func toggleRead() async {
        await model.toggleRead()
        await environment.sidebar.load()
    }
}
