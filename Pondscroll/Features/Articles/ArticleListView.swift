//
//  ArticleListView.swift
//  Pondscroll
//

import SwiftUI

/// Pane 2 — the article list.
///
/// Top to bottom: the selected feed or category, a count beneath it, an
/// optional search field, then date-grouped rows. A floating bar sits at the
/// bottom with mark-all-as-read on the left, the unread/all filter centred, and
/// search and text options on the right.
///
/// The pane's type scale is the user's, not the reader's — see `typography`.
///
/// Nothing here reads a `ModelContext`. Everything comes from
/// `ArticleListModel` over the store protocols, and every read-state change
/// goes through `PendingOperationQueue`.
struct ArticleListView: View {

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase

    /// What Pane 1 has selected.
    let scope: ArticleQuery.Scope
    /// The detail column's stack. Watched rather than driven: a push is how the
    /// view learns which article became sticky.
    @Binding var path: [String]
    /// An article a launch restore wants opened, pushed from here and cleared.
    ///
    /// Pushed by this view rather than by `RootView` because
    /// `navigationDestination(for:)` below is what makes a `String` in the path
    /// mean anything, and it exists only while this view does — see
    /// `RootView.pendingArticleID`.
    @Binding var pendingArticleID: String?

    @State private var isSearching = false
    @FocusState private var isSearchFocused: Bool

    /// Dynamic Type's multiplier, as a number this view can do arithmetic with.
    ///
    /// `@ScaledMetric` is the only way to read it: the pane's fonts are built
    /// from an explicit point size now, and `Font.system(size:)` doesn't scale
    /// itself. Seeded at 1 so it *is* the ratio. See `ListTypography`.
    @ScaledMetric(relativeTo: .body) private var dynamicTypeScale: Double = 1
    /// The `List`'s own selection, held explicitly so it can be cleared.
    ///
    /// Without a binding here the `List` still tracks a selection — it just
    /// doesn't tell anyone — and on macOS that made the reader unopenable a
    /// second time: close it, click the same row, and nothing happened, because
    /// the row was still selected and selecting it again is not a change. A
    /// different row opened normally, which is what made it look like a data
    /// bug rather than a `List` one. Cleared below whenever the stack empties.
    @State private var selectedRow: String?

    private var model: ArticleListModel { environment.articleList }

    /// Pane 2's type scale: the user's size and family, times whatever Dynamic
    /// Type is set to. Nothing in this pane reads the reader's setting.
    private var typography: ListTypography {
        var typography = environment.settings.listTypography
        typography.dynamicTypeScale = dynamicTypeScale
        return typography
    }

    /// Feed titles and favicons for the rows. Taken from the sidebar's snapshots
    /// rather than fetched again — Pane 1 has already loaded them, and there are
    /// as many as the user has subscriptions.
    private var feedsByID: [String: FeedSnapshot] {
        environment.sidebar.feedsByID
    }

    var body: some View {
        @Bindable var model = environment.articleList

        list(searchText: $model.searchText, groups: model.groups)
        .listStyle(.plain)
        // Chunk 4's launch test asserts on this identifier. It stays on the
        // `List` itself so it exists with an empty cache too.
        .accessibilityIdentifier("articles.root")
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // The row insets below only reach as far as the rows. The gap between
        // the title block and the first date header is the `List`'s own section
        // spacing — around 30pt of it on a phone, which is what made the top of
        // this pane read as empty. iOS-only: there is no such modifier on macOS,
        // where the default is already tight.
        .listSectionSpacing(Spacing.tight)
        #endif
        .navigationDestination(for: String.self) { id in
            ArticleReaderView(articleID: id, path: $path)
        }
        // The same sync Pane 1 pulls for. Nothing here reloads the list
        // afterwards on purpose: `refresh(userInitiated:)` moves `lastSyncedAt`
        // when it lands, and the `onChange` below is already watching it.
        .refreshable {
            await environment.refresh(userInitiated: true)
        }
        // Overlay first, bar second. The other order puts the empty state over
        // the bottom bar — which paints across it and, worse, takes it out of
        // the accessibility tree entirely.
        .overlay {
            emptyState
                // The overlay covers the whole list, and an empty list is
                // exactly when its "Pull down to sync." advice is on screen.
                // Passing touches through is what leaves the pull reachable
                // underneath it. Nothing in `emptyState` is interactive.
                .allowsHitTesting(false)
        }
        .safeAreaInset(edge: .bottom) {
            // Its own view, so only what the bar shows can redraw its glass.
            // See `ArticleListBottomBar`.
            ArticleListBottomBar(
                isSearching: $isSearching,
                title: title
            )
        }
        .task(id: scope) {
            // A `task` is cancelled when its view disappears and started again
            // when it reappears — and pushing the reader *is* a disappearance
            // for this pane. Without the guard, closing the reader ran this
            // whole load again for a scope that had not moved, alongside the
            // one `onChange(of: path)` already asks for: three identical
            // 500-row fetches queued on the one store actor, which is what the
            // hitch on closing an article turned out to be.
            if model.setScope(scope) || !model.hasLoaded {
                await model.load()
            }
            // After the load, so the row underneath the reader is already there
            // when it is closed again.
            //
            // Here *and* in the `onChange` below, because which one fires
            // depends on the platform. A phone launches with no selection, so
            // this view doesn't exist yet when the restore runs and its first
            // task is what finds the article waiting; an iPad has had the detail
            // column on screen since launch, so the task has already run with
            // nothing to push and the change is what arrives.
            restorePendingArticle()
        }
        .onChange(of: pendingArticleID) { _, _ in
            restorePendingArticle()
        }
        // A sync rewrites the cache underneath this list.
        //
        // `onChange` rather than `task(id:)` for the same reason as above: a
        // `task` keyed on this reruns every time the pane reappears, and coming
        // back from the reader is not a sync.
        .onChange(of: environment.lastSyncedAt) {
            Task { await model.load() }
        }
        .onChange(of: path) { _, newPath in
            // A push means the reader was opened on that article; it becomes the
            // sticky one. A pop means it may have been marked read while it was
            // open, so the list is re-read either way.
            if let opened = newPath.last {
                model.open(opened)
            } else {
                // The reader popped. Dropping the selection is what lets the
                // same row be clicked again — see `selectedRow`. The row stays
                // highlighted regardless, because sticky read paints it through
                // `listRowBackground` rather than through selection.
                selectedRow = nil
            }
            Task { await reload() }
        }
        // Debounced in the model, and not `task(id:)` for the same reason as
        // above. Here rather than on the field, which closing search removes in
        // the same update that clears the text — the clear has to land.
        .onChange(of: model.searchText) {
            model.searchTextChanged()
        }
        // The search button only flips `isSearching`; the focus and the clear
        // follow from here, which keeps a closure out of the bar's inputs.
        .onChange(of: isSearching) { _, searching in
            isSearchFocused = searching
            if !searching {
                model.searchText = ""
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // A list left open across midnight has "TODAY" headers that are no
            // longer today. Re-grouping re-reads the clock.
            guard phase == .active else { return }
            Task { await model.load() }
        }
    }

    // MARK: - The list

    /// The one place the two platforms genuinely differ.
    ///
    /// macOS needs an explicit selection binding, because without one the
    /// `List` keeps a selection nobody can clear and re-clicking the row the
    /// reader was last opened from does nothing at all. iOS must *not* have
    /// one: a selection binding there takes the tap for selection and the
    /// `NavigationLink` never fires, which trades a Mac-only defect for an
    /// everywhere-else one. Verified both ways on all three platforms.
    ///
    /// Everything inside is identical, so the rows themselves stay one code
    /// path.
    @ViewBuilder
    private func list(
        searchText: Binding<String>,
        groups: [ArticleGroup]
    ) -> some View {
        #if os(macOS)
        List(selection: $selectedRow) {
            listContent(searchText: searchText, groups: groups)
        }
        #else
        List {
            listContent(searchText: searchText, groups: groups)
        }
        #endif
    }

    @ViewBuilder
    private func listContent(
        searchText: Binding<String>,
        groups: [ArticleGroup]
    ) -> some View {
        headerSection(searchText: searchText)

        ForEach(groups) { group in
            Section {
                ForEach(group.articles) { article in
                    row(article)
                }
            } header: {
                Text(group.title)
                    .font(typography.dateHeader)
                    .foregroundStyle(Palette.tertiaryText)
                    .textCase(nil)
                    .listRowInsets(Self.groupHeaderInsets)
                    .accessibilityIdentifier("articles.group")
            }
        }
    }

    // MARK: - Header

    private func headerSection(searchText: Binding<String>) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text(title)
                    .font(typography.listTitle)
                    .foregroundStyle(Palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    // Labelled explicitly for the same reason Pane 1's host is:
                    // AppKit otherwise reports an empty label for a `Text` in a
                    // list row.
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("articles.title")

                Text(subtitle)
                    .font(typography.listSubtitle)
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityLabel(subtitle)
                    .accessibilityIdentifier("articles.subtitle")

                if isSearching {
                    searchField(text: searchText)
                        .padding(.top, Spacing.small)
                }
            }
            .listRowInsets(Self.headerInsets)
            .listRowSeparator(.hidden)
            .selectionDisabled()
        }
    }

    // MARK: - Row metrics

    /// Every row in this pane sets its own insets, because the default ones are
    /// built for a settings list rather than a dense feed: a plain `List` gives
    /// each row roughly 11pt above and below, so two headlines sit 30pt apart
    /// and the title block ends a full gap short of the first date header. The
    /// three constants below are one vertical rhythm, and they share a leading
    /// edge so the title, the date headers and the rows stay aligned — which is
    /// the reason they're set together rather than only where a gap was
    /// complained about.
    private static let headerInsets = EdgeInsets(
        top: Spacing.small,
        leading: Spacing.large,
        bottom: Spacing.tight,
        trailing: Spacing.large
    )
    private static let groupHeaderInsets = EdgeInsets(
        top: Spacing.small,
        leading: Spacing.large,
        bottom: Spacing.tight,
        trailing: Spacing.large
    )
    private static let rowInsets = EdgeInsets(
        top: Spacing.small,
        leading: Spacing.large,
        bottom: Spacing.small,
        trailing: Spacing.large
    )

    private var title: String {
        switch scope {
        case .all:
            "Unread"
        case .category(let id):
            environment.sidebar.categories.first { $0.id == id }?.name ?? "Category"
        case .feed(let id):
            feedsByID[id]?.title ?? "Feed"
        }
    }

    /// The scope's unread count normally, the match count while searching —
    /// mirroring what the list is actually showing.
    private var subtitle: String {
        if isSearching, model.query.normalizedSearchText != nil {
            let noun = model.matchCount == 1 ? "Item" : "Items"
            return "Filtering: \(model.matchCount) \(noun)"
        }
        let noun = model.scopeUnreadCount == 1 ? "Unread Item" : "Unread Items"
        return "\(model.scopeUnreadCount) \(noun)"
    }

    private func searchField(text: Binding<String>) -> some View {
        HStack(spacing: Spacing.small) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.tertiaryText)

            TextField("Search", text: text)
                .textFieldStyle(.plain)
                .foregroundStyle(Palette.primaryText)
                .focused($isSearchFocused)
                .submitLabel(.search)
                .accessibilityIdentifier("articles.search.field")
                #if os(iOS)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                #endif

            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("articles.search.clear")
            }
        }
        .padding(.horizontal, Spacing.medium)
        .padding(.vertical, Spacing.small)
        .background(Palette.selection, in: .rect(cornerRadius: Metrics.cornerRadius * 2))
        // A control inside a list row, so the row must contain rather than
        // merge its subtree — otherwise the field is unreachable, exactly as
        // Pane 1's disclosure chevron was.
        .accessibilityElement(children: .contain)
    }

    // MARK: - Rows

    private func row(_ article: ArticleRow) -> some View {
        NavigationLink(value: article.id) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                    Text(feedTitle(for: article).localizedUppercase)
                        .font(typography.articleSource)
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: Spacing.small)
                    Text(article.publishedAt, format: .dateTime.hour().minute())
                        .font(typography.articleTime)
                        .foregroundStyle(Palette.secondaryText)
                        .monospacedDigit()
                        // Never truncates, for the same reason Pane 1's unread
                        // count doesn't: it can't be guessed from context.
                        .fixedSize()
                }
                // Lines the source up with the title rather than the favicon.
                .padding(.leading, Metrics.faviconSize + Spacing.small)

                HStack(alignment: .top, spacing: Spacing.small) {
                    FeedIconView(iconData: feedsByID[article.feedID]?.iconData)
                    Text(displayTitle(for: article))
                        .font(typography.articleTitle)
                        .foregroundStyle(article.isRead ? Palette.secondaryText : Palette.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel(for: article))
        }
        .listRowInsets(Self.rowInsets)
        .listRowSeparator(.hidden)
        // The sticky article stays highlighted on return from the reader, which
        // is the visible half of "stays visible and selected".
        .listRowBackground(
            article.id == model.stickyArticleID ? Palette.selection : Color.clear
        )
        .accessibilityIdentifier("articles.row.\(article.id)")
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await toggleRead(article) }
            } label: {
                Label(
                    article.isRead ? "Unread" : "Read",
                    systemImage: article.isRead ? "circle" : "checkmark.circle"
                )
            }
            .tint(Palette.accent)
        }
        // The swipe has no equivalent on a Mac trackpad worth relying on, and a
        // custom accessibility action is not something XCUITest or a keyboard
        // reaches either.
        .contextMenu {
            Button(article.isRead ? "Mark as Unread" : "Mark as Read") {
                Task { await toggleRead(article) }
            }
        }
        .accessibilityAction(named: article.isRead ? "Mark as unread" : "Mark as read") {
            Task { await toggleRead(article) }
        }
    }

    private func feedTitle(for article: ArticleRow) -> String {
        feedsByID[article.feedID]?.title ?? "Unknown feed"
    }

    private func displayTitle(for article: ArticleRow) -> String {
        article.title.isEmpty ? "Untitled" : article.title
    }

    /// One spoken line per row — source, time, headline, read state — rather
    /// than four fragments VoiceOver reads in isolation.
    private func accessibilityLabel(for article: ArticleRow) -> String {
        let time = article.publishedAt.formatted(date: .omitted, time: .shortened)
        let state = article.isRead ? "read" : "unread"
        return "\(feedTitle(for: article)), \(time), \(displayTitle(for: article)), \(state)"
    }

    // MARK: - Empty states

    @ViewBuilder
    private var emptyState: some View {
        if let failure = model.failure {
            ContentUnavailableView(
                "Couldn't read the cache",
                systemImage: "exclamationmark.triangle",
                description: Text(failure)
            )
        } else if model.hasLoaded, model.groups.isEmpty {
            if model.query.normalizedSearchText != nil {
                ContentUnavailableView.search(text: model.searchText)
            } else if model.readFilter == .unread {
                ContentUnavailableView(
                    "No unread articles",
                    systemImage: "checkmark.circle",
                    description: Text("Everything here has been read.")
                )
            } else {
                ContentUnavailableView(
                    "Nothing here yet",
                    systemImage: "tray",
                    description: Text("Pull down to sync.")
                )
            }
        }
    }

    // MARK: - Actions

    /// Pushes the article a launch restore left waiting, once.
    ///
    /// Cleared as it is taken, so the two callers above can't push it twice and
    /// a later scope change can't push it again.
    private func restorePendingArticle() {
        guard let pending = pendingArticleID else { return }
        pendingArticleID = nil
        path = [pending]
    }

    private func toggleRead(_ article: ArticleRow) async {
        await model.toggleRead(article)
        // Pane 1's counts come from the same cache and have just changed.
        await environment.sidebar.load()
    }

    private func reload() async {
        await model.load()
        await environment.sidebar.load()
    }
}

// MARK: - Bottom bar

/// Pane 2's floating Liquid Glass bar: mark-all-as-read, the unread/all
/// filter, search, and text options.
///
/// **Its own view on purpose.** Built inline, the bar was part of
/// `ArticleListView.body`, so anything that body reads redrew the glass: the
/// rows, the sidebar's feed snapshots (which change as each favicon lands
/// during a sync), the sync time and the type scale. As a separate view it
/// reads only the unread count, the read filter, the search binding and
/// the scope's title, which the mark-all confirmation names. The
/// glass warning in #123 had a different cause; see `GlassOnceInWindow`.
///
/// Its inputs are bindings rather than closures for the same reason: SwiftUI
/// can't compare closures, so a closure input would redraw it on every parent
/// update. The list watches `isSearching` and does the focus and the clear.
private struct ArticleListBottomBar: View {

    @Environment(AppEnvironment.self) private var environment

    @Binding var isSearching: Bool
    /// The scope's name, for the mark-all confirmation's message.
    let title: String

    @State private var isConfirmingMarkAll = false
    @State private var isShowingTypography = false

    private var model: ArticleListModel { environment.articleList }

    var body: some View {
        HStack(spacing: Spacing.small) {
            Button {
                isConfirmingMarkAll = true
            } label: {
                Image(systemName: "checkmark.circle")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Nothing unread means `markAllRead(in:)` would return nil and do
            // nothing, so the confirmation is skipped by never offering it.
            .disabled(model.scopeUnreadCount == 0)
            .foregroundStyle(
                model.scopeUnreadCount == 0 ? Palette.tertiaryText : Palette.secondaryText
            )
            .accessibilityLabel("Mark all as read")
            .accessibilityIdentifier("articles.bar.markAllRead")
            // On the button, not the list (#126). A dialog's popover points at
            // the view it's attached to, and on the list it floated near the
            // top of the screen. Here it pops up just above the bar with its
            // arrow on the button. The Mac centres it over the window wherever
            // it's attached.
            .confirmationDialog(
                "Mark all as read?",
                isPresented: $isConfirmingMarkAll,
                titleVisibility: .visible
            ) {
                Button("Mark \(model.scopeUnreadCount) as Read", role: .destructive) {
                    Task { await markAllRead() }
                }
                .accessibilityIdentifier("articles.markAllRead.confirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Every unread article in \(title) is marked read, here and on the server. "
                    + "The search field doesn't narrow this."
                )
            }

            Spacer(minLength: 0)

            filterButton(
                .unread,
                systemImage: "circle",
                label: "Show unread only",
                identifier: "articles.bar.unread"
            )
            filterButton(
                .all,
                systemImage: "line.3.horizontal",
                label: "Show all articles",
                identifier: "articles.bar.all"
            )

            Spacer(minLength: 0)

            Button {
                isSearching.toggle()
            } label: {
                Image(systemName: "magnifyingglass")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(isSearching ? Palette.accent : Palette.secondaryText)
            .accessibilityLabel(isSearching ? "Hide search" : "Search")
            .accessibilityIdentifier("articles.bar.search")

            Button {
                isShowingTypography = true
            } label: {
                Image(systemName: "textformat.size")
                    .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.secondaryText)
            .accessibilityLabel("Text options")
            .accessibilityIdentifier("articles.bar.typography")
            .popover(isPresented: $isShowingTypography) {
                typographyControls
                    // Same reason as the reader's: an iPhone otherwise adapts
                    // the popover into a sheet, which covers the list it is
                    // restyling.
                    .presentationCompactAdaptation(.popover)
            }
        }
        .font(.title3)
        .padding(.horizontal, Spacing.large)
        .modifier(GlassOnceInWindow())
        .padding(.horizontal, Spacing.large)
        .padding(.bottom, Spacing.small)
        // **No identifier on this container.** An accessibility identifier on a
        // container propagates down and overwrites the identifier of every
        // descendant — all three bar buttons came back as `articles.bar` and
        // none of them could be addressed. That's the opposite direction from
        // Chunk 4's finding, where a `List` row absorbed a child's identifier.
    }

    private func markAllRead() async {
        await model.markAllRead()
        // Pane 1's counts come from the same cache and have just changed.
        await environment.sidebar.load()
    }

    // MARK: - Typography controls

    /// Pane 2's size and family, laid out like the reader's popover and wired
    /// to the *other* pair of settings. The two surfaces are deliberately
    /// twins: same controls, same order, different storage.
    private var typographyControls: some View {
        @Bindable var settings = environment.settings

        return VStack(alignment: .leading, spacing: Spacing.medium) {
            HStack {
                Text("Text Size")
                    .foregroundStyle(Palette.primaryText)
                Spacer(minLength: Spacing.large)
                Button {
                    settings.decreaseListFontSize()
                } label: {
                    Image(systemName: "textformat.size.smaller")
                }
                .disabled(!settings.canDecreaseListFontSize)
                .accessibilityLabel("Smaller text")
                .accessibilityIdentifier("articles.type.smaller")

                // network-rule: `AppSettings.clamp` bounded it.
                Text("\(Int(settings.listFontSize.rounded()))")
                    .monospacedDigit()
                    .frame(minWidth: 28)
                    .foregroundStyle(Palette.secondaryText)
                    // network-rule: `AppSettings.clamp` bounded it.
                    .accessibilityLabel("Text size \(Int(settings.listFontSize.rounded()))")
                    .accessibilityIdentifier("articles.type.size")

                Button {
                    settings.increaseListFontSize()
                } label: {
                    Image(systemName: "textformat.size.larger")
                }
                .disabled(!settings.canIncreaseListFontSize)
                .accessibilityLabel("Larger text")
                .accessibilityIdentifier("articles.type.larger")
            }

            Picker("Font", selection: $settings.listFontFamily) {
                ForEach(AppFontFamily.allCases) { family in
                    Text(family.displayName).tag(family)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("articles.type.family")

            Button("Reset to Defaults") {
                settings.resetListTypography()
            }
            .disabled(settings.isListTypographyDefault)
            .accessibilityIdentifier("articles.type.reset")
        }
        .padding(Spacing.large)
        .frame(minWidth: 280)
        // The controls are chrome, not list content: they keep the system's
        // type scale whatever the list is set to.
        .font(.body)
    }

    private func filterButton(
        _ filter: ArticleQuery.ReadFilter,
        systemImage: String,
        label: String,
        identifier: String
    ) -> some View {
        let isActive = model.readFilter == filter
        return Button {
            guard !isActive else { return }
            model.setReadFilter(filter)
            Task { await model.load() }
        } label: {
            Image(systemName: systemImage)
                .frame(minWidth: Metrics.tapTarget, minHeight: Metrics.tapTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? Palette.accent : Palette.secondaryText)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }
}

/// The bar's Liquid Glass, added only once the bar is in a window (#123).
///
/// On an iPhone, Pane 2 is built behind Pane 1 at launch even though nothing
/// shows it, and its view stays out of any window until the user opens a
/// feed. Glass in that state takes every data change (the launch sync, a
/// pull to refresh) without drawing. Then backgrounding the app redraws the
/// whole hierarchy for the app switcher's snapshots, and the unshown glass
/// logged "glassEffect() tried to update multiple times per frame". It
/// happened once per launch, and never after the list had been on screen.
///
/// **Absent, not `Glass.identity`.** Identity glass logs the same warning, so
/// the modifier itself has to be missing. `onAppear` and the view's geometry
/// can't tell the cases apart either: both fire, and both match, for the
/// unshown list. The probe's `didMoveToWindow` is the signal that differs.
///
/// Sticky: once in a window it keeps its glass, so pushing the reader and
/// coming back doesn't rebuild the bar. iOS only, because the Mac never logs
/// this and has no collapsed split view hiding the list.
private struct GlassOnceInWindow: ViewModifier {

    #if os(iOS)
    @State private var hasBeenInWindow = false

    func body(content: Content) -> some View {
        let probed = content.background {
            WindowProbe {
                if !hasBeenInWindow { hasBeenInWindow = true }
            }
        }
        if hasBeenInWindow {
            probed.glassEffect(.regular, in: .capsule)
        } else {
            probed
        }
    }
    #else
    func body(content: Content) -> some View {
        content.glassEffect(.regular, in: .capsule)
    }
    #endif
}

#if os(iOS)
/// An empty `UIView` that reports when it first enters a window.
private struct WindowProbe: UIViewRepresentable {

    let onEnterWindow: () -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onEnterWindow = onEnterWindow
        // Never in the way of a tap or VoiceOver; it only watches.
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onEnterWindow = onEnterWindow
    }

    final class ProbeView: UIView {
        var onEnterWindow: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            onEnterWindow?()
        }
    }
}
#endif
