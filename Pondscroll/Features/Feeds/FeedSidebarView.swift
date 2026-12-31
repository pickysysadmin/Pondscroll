//
//  FeedSidebarView.swift
//  Pondscroll
//

import SwiftUI

/// Pane 1 — the feed sidebar.
///
/// Top to bottom: settings button, server host, last sync time, total unread,
/// a `Feeds` header, then the categories with their feeds nested beneath.
///
/// Nothing here reads a `ModelContext`. The tree and every count come from
/// `SidebarModel`, which goes through the store protocols.
struct FeedSidebarView: View {

    @Environment(AppEnvironment.self) private var environment
    @Binding var selection: ArticleQuery.Scope?
    /// The gear, on iOS only. macOS reaches Settings through its own scene on
    /// ⌘, — see the toolbar below.
    @Binding var isShowingSettings: Bool

    /// Where the refresh arrow is pointing. Driven by `turnTheArrow()`.
    @State private var arrowAngle: Double = 0
    @State private var isArrowTurning = false

    private var model: SidebarModel { environment.sidebar }

    /// Read straight off Pane 2 rather than mirrored into `SidebarModel`. One
    /// filter, one owner: a copy here would need syncing at every place the
    /// toggle is tapped, and `@Observable` already redraws this view when the
    /// list model's filter changes.
    private var unreadOnly: Bool { environment.articleList.readFilter == .unread }

    private var visibleCategories: [SidebarModel.CategoryRow] {
        model.visibleCategories(unreadOnly: unreadOnly, pinning: selection)
    }

    private var visibleUncategorizedFeeds: [SidebarModel.FeedRow] {
        model.visibleUncategorizedFeeds(unreadOnly: unreadOnly, pinning: selection)
    }

    var body: some View {
        List(selection: $selection) {
            headerSection
            unreadSection
            feedsSection
        }
        .listStyle(.sidebar)
        #if os(iOS)
        // The focused selection's fill (#129). It reaches everything in the
        // list, so a control added here that uses the default blue needs
        // `.tint(.blue)` back. The Mac ignores a tint here and has
        // `focusedSelectionBackground()` on each row instead.
        .tint(Palette.focusedSelection)
        #endif
        // No custom list background on purpose. The system sidebar material
        // *is* Liquid Glass on iOS 26 and macOS 26; painting over it with
        // `Palette.sidebarBackground` would opt the chrome out of it.
        .accessibilityIdentifier("sidebar.root")
        .navigationTitle("Pondscroll")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable {
            await environment.refresh(userInitiated: true)
        }
        .toolbar {
            // iOS only, deliberately. On macOS `placement: .navigation` puts the
            // gear in the unified window toolbar beside Pane 2's title rather
            // than over the sidebar, and the platform already has a place for
            // Settings: the `Settings` scene on ⌘, that `PondscrollApp` declares.
            #if !os(macOS)
            ToolbarItem(placement: .navigation) {
                Button {
                    isShowingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("sidebar.settings")
            }
            #endif
            // Issue #120. On a phone Pane 2's bottom bar — the filter's only
            // other home — is a push away, and getting there needs a row that
            // the filter itself may be hiding. iOS rather than a size-class
            // check, for the same reason as the gear: iPad gets a second copy
            // of a control it can already see, which costs nothing, and the
            // app keeps its one code path for every width.
            #if os(iOS)
            ToolbarItem(placement: .primaryAction) {
                readFilterToggle
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Button {
                    turnTheArrow()
                    Task { await environment.refresh(userInitiated: true) }
                } label: {
                    // `Image` and not `Label`, which is why the first two
                    // attempts at this animated on the Mac and stood still on
                    // iOS. UIKit bridges a toolbar button whose label is a
                    // `Label` into a `UIBarButtonItem`, taking the title and
                    // the symbol's name and dropping every modifier attached
                    // to either — the rotation among them. An `Image` is
                    // hosted as a view and keeps them. Verified on the
                    // simulator: of `Label {} icon: {}`, a rotated whole
                    // `Label`, a bare `Image`, an `Image` in an `HStack` and a
                    // `symbolEffect`, only the two `Label` spellings were
                    // static. AppKit hosts all of them, so the Mac never
                    // showed the difference.
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(arrowAngle))
                        // The title the `Label` used to carry. Kept explicitly
                        // so VoiceOver still announces the button, which
                        // `AccessibilityTests.testSidebarToolbarIsLabelled`
                        // holds this view to.
                        .accessibilityLabel("Refresh")
                }
                .disabled(environment.syncState.isSyncing || environment.needsAccount)
                .accessibilityIdentifier("sidebar.refresh")
            }
        }
        // Pull-to-refresh and the automatic sync never touch the button, so the
        // arrow follows `syncState` as well as the tap. `turnTheArrow` is safe
        // to call from both: it is a no-op while a turn is already running.
        .onChange(of: environment.syncState.isSyncing) { _, isSyncing in
            if isSyncing { turnTheArrow() }
        }
    }

    // MARK: - Read filter

    /// The same filter as Pane 2's unread/all pair, as one toggle: filled while
    /// only the unread are shown.
    ///
    /// Writes through `ArticleListModel.setReadFilter(_:)`, so the choice is
    /// remembered across launches exactly as a tap in Pane 2 would be, and
    /// reloads the list here rather than leaving it to the next scope change —
    /// tapping the scope Pane 2 already holds is not a change, and its rows
    /// would come back under the old filter.
    ///
    /// An `Image`, not a `Label`, for the reason the refresh button gives:
    /// UIKit bridges a `Label` into a bar button item and drops the modifiers,
    /// the selected trait among them.
    private var readFilterToggle: some View {
        Button {
            let list = environment.articleList
            list.setReadFilter(unreadOnly ? .all : .unread)
            Task { await list.load() }
        } label: {
            Image(
                systemName: unreadOnly
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
            .accessibilityLabel("Show unread only")
            .accessibilityAddTraits(unreadOnly ? [.isSelected] : [])
        }
        .accessibilityIdentifier("sidebar.unreadOnly")
    }

    // MARK: - Refresh animation

    /// One turn of the arrow, in seconds.
    private static let arrowTurn: TimeInterval = 0.8

    /// Turns the refresh arrow clockwise: one full revolution at minimum, and
    /// more while the sync is still running.
    ///
    /// A LAN sync can finish inside a single frame, which is why this is not
    /// simply bound to `syncState.isSyncing`: an animation that starts and is
    /// cancelled between two frames shows the reader nothing at all, so the tap
    /// buys a whole revolution whether the work outlasts it or not. Whole turns
    /// also mean the arrow always comes to rest where it started rather than
    /// stopping at whatever angle the last byte happened to arrive at.
    private func turnTheArrow() {
        guard !isArrowTurning else { return }
        isArrowTurning = true

        Task { @MainActor in
            repeat {
                withAnimation(.linear(duration: Self.arrowTurn)) {
                    arrowAngle += 360
                }
                // network-rule: a constant.
                try? await Task.sleep(for: .seconds(Self.arrowTurn))
            } while environment.syncState.isSyncing

            // Wound back to an equivalent angle now that nothing is animating,
            // so a long-lived window cannot accumulate a large `Double`.
            arrowAngle = arrowAngle.truncatingRemainder(dividingBy: 360)
            isArrowTurning = false
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text(environment.serverHost)
                    .font(Typography.serverName)
                    .foregroundStyle(Palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    // Labelled explicitly: AppKit reports an empty label for a
                    // `Text` carrying only an identifier, which leaves VoiceOver
                    // announcing nothing at all for the server name.
                    .accessibilityLabel(environment.serverHost)
                    .accessibilityIdentifier("sidebar.host")

                Text(syncStatus)
                    .font(Typography.syncStatus)
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityLabel(syncStatus)
                    .accessibilityIdentifier("sidebar.syncStatus")

                if let message = environment.syncState.message {
                    banner(message, isError: environment.syncState == .failed(message))
                } else if let failure = environment.startupFailure {
                    banner(failure, isError: true)
                }
            }
            .padding(.vertical, Spacing.small)
            .listRowSeparator(.hidden)
            // Not selectable — it's a title block, not a destination.
            .selectionDisabled()
        }
    }

    private var syncStatus: String {
        SyncStatusText.describe(
            state: environment.syncState,
            lastSyncedAt: environment.lastSyncedAt
        )
    }

    /// The non-blocking error state. A push that failed or a truncated unread
    /// list both leave the app perfectly usable, so this reports rather than
    /// interrupts.
    private func banner(_ message: String, isError: Bool) -> some View {
        Label(message, systemImage: isError ? "exclamationmark.triangle" : "info.circle")
            .font(Typography.syncStatus)
            .foregroundStyle(isError ? Palette.accent : Palette.secondaryText)
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.tight)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.cornerRadius * 2))
            .accessibilityIdentifier("sidebar.banner")
    }

    // MARK: - Unread

    private var unreadSection: some View {
        Section {
            row(
                title: "Unread",
                font: Typography.sidebarSection,
                count: model.totalUnread,
                identifier: "sidebar.row.all"
            )
            .focusedSelectionBackground()
            .tag(ArticleQuery.Scope.all)
        }
    }

    // MARK: - Feeds

    private var feedsSection: some View {
        Section {
            ForEach(visibleCategories) { category in
                categoryRow(category)
                if !category.isCollapsed {
                    ForEach(category.feeds) { feed in
                        feedRow(feed, indented: true)
                    }
                }
            }
            // Feeds the server files under no folder sit at the same level as
            // the categories rather than under an invented one.
            ForEach(visibleUncategorizedFeeds) { feed in
                feedRow(feed, indented: false)
            }
            if let message = emptyMessage {
                emptyRow(message)
            }
        } header: {
            Text("Feeds")
                .font(Typography.sidebarSection)
                .foregroundStyle(Palette.primaryText)
                .textCase(nil)
        }
    }

    /// What the empty tree means, or nil while there's anything to draw.
    ///
    /// Kept apart from the row so the two ways of being empty stay distinct: a
    /// cache with no feeds in it at all, and a filter that has hidden every one
    /// of them.
    private var emptyMessage: String? {
        guard model.hasLoaded,
              visibleCategories.isEmpty,
              visibleUncategorizedFeeds.isEmpty
        else { return nil }
        return model.feedSnapshots.isEmpty ? "No feeds yet" : "Nothing unread"
    }

    /// Drawn because the `Feeds` header over blank space reads as a load that
    /// failed rather than a queue that has been cleared.
    private func emptyRow(_ message: String) -> some View {
        Text(message)
            .font(Typography.syncStatus)
            .foregroundStyle(Palette.secondaryText)
            .padding(.vertical, Spacing.tight)
            .accessibilityIdentifier("sidebar.empty")
            // Not a destination — there is nothing behind it to scope Pane 2 to.
            .selectionDisabled()
    }

    private func categoryRow(_ category: SidebarModel.CategoryRow) -> some View {
        HStack(spacing: Spacing.small) {
            // A button rather than a `DisclosureGroup`: tapping the row selects
            // the category for Pane 2, and only the chevron toggles disclosure.
            Button {
                Task { await model.setCollapsed(!category.isCollapsed, categoryID: category.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(category.isCollapsed ? 0 : 90))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SidebarRowStyle(color: Palette.secondaryText))
                    .frame(width: Metrics.faviconSize, height: Metrics.faviconSize)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(category.isCollapsed ? "Expand \(category.name)" : "Collapse \(category.name)")
            .accessibilityIdentifier("sidebar.disclosure.\(category.id)")

            row(
                title: category.name,
                font: Typography.categoryName,
                count: category.unreadCount,
                identifier: "sidebar.category.\(category.id)"
            )
        }
        // `.contain`, not the default. A selectable `List` row otherwise merges
        // its whole subtree into one accessibility element, which swallowed the
        // chevron button entirely — the row took the button's label and the
        // button became unreachable to VoiceOver and to XCUITest alike.
        .accessibilityElement(children: .contain)
        .focusedSelectionBackground()
        .tag(ArticleQuery.Scope.category(category.id))
    }

    private func feedRow(_ feed: SidebarModel.FeedRow, indented: Bool) -> some View {
        HStack(spacing: Spacing.small) {
            FeedIconView(iconData: feed.iconData)
            row(
                title: feed.title,
                font: Typography.feedName,
                count: feed.unreadCount,
                identifier: "sidebar.feed.\(feed.id)"
            )
        }
        .padding(.leading, indented ? Spacing.section : 0)
        .accessibilityElement(children: .contain)
        .focusedSelectionBackground()
        .tag(ArticleQuery.Scope.feed(feed.id))
    }

    // MARK: - Pieces

    /// A title with its unread count, as one accessibility element.
    ///
    /// The count is spoken as part of the label rather than left as a loose
    /// number after the name — "Ars Technica, 12 unread" instead of
    /// "Ars Technica" then "12".
    private func row(
        title: String,
        font: Font,
        count: Int,
        identifier: String
    ) -> some View {
        HStack(spacing: Spacing.small) {
            Text(title)
                .font(font)
                .foregroundStyle(SidebarRowStyle(color: Palette.primaryText))
                .lineLimit(1)
                // Without this the title yields width to the spacer and
                // truncates while there's still room beside the count.
                .layoutPriority(1)
            Spacer(minLength: Spacing.small)
            unreadBadge(count)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 0 ? "\(title), \(count) unread" : title)
        .accessibilityIdentifier(identifier)
    }

    /// Nothing is drawn for zero — a column of "0"s is noise, and Reeder
    /// Classic doesn't draw them either.
    @ViewBuilder
    private func unreadBadge(_ count: Int) -> some View {
        if count > 0 {
            Text(count.formatted())
                .font(Typography.unreadCount)
                .foregroundStyle(SidebarRowStyle(color: Palette.secondaryText))
                .monospacedDigit()
                // Never truncates. A narrow sidebar was rendering "20" as "…",
                // which is worse than a shortened feed name — the count is the
                // one thing on the row that can't be guessed from context.
                .fixedSize()
        }
    }
}

private extension View {
    /// Draws `Palette.focusedSelection` over the Mac's own fill for the focused
    /// row (#129), which is the bare accent color. On iOS the list's tint sets it.
    func focusedSelectionBackground() -> some View {
        #if os(macOS)
        listRowBackground(FocusedSelectionBackground())
        #else
        self
        #endif
    }
}

#if os(macOS)
/// The shape and inset of the system's selection, measured on macOS 27. Clear
/// unless the row is the focused selection, so the grey one shows through.
private struct FocusedSelectionBackground: View {
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(backgroundProminence == .increased ? Palette.focusedSelection : .clear)
            .padding(.horizontal, 10)
    }
}
#endif

/// The line beneath the server host.
///
/// Separated from the view so the branch selection is testable; the formatted
/// date itself is locale-dependent and deliberately not asserted on.
nonisolated enum SyncStatusText {
    static func describe(state: SyncState, lastSyncedAt: Date?) -> String {
        if state.isSyncing { return "Syncing…" }
        guard let lastSyncedAt else { return "Never synced" }
        return "Updated " + relative(lastSyncedAt)
    }

    private static func relative(_ date: Date) -> String {
        let formatter = DateFormatter()
        // "Today at 11:16 AM" — `doesRelativeDateFormatting` is what turns the
        // date half into "Today" / "Yesterday".
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}
