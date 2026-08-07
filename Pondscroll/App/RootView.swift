//
//  RootView.swift
//  Pondscroll
//

import SwiftUI

/// The adaptive shell: Pane 1 in the sidebar, Pane 2 in the detail column, and
/// Pane 3 pushed onto the detail column's stack.
///
/// One code path for all three platforms. `NavigationSplitView` collapses to a
/// stack on iPhone by itself, which is the single-codebase principle doing its
/// job — there is no `horizontalSizeClass` branch anywhere in Pondscroll.
struct RootView: View {

    @Environment(AppEnvironment.self) private var environment

    /// Nil at launch, deliberately.
    ///
    /// A collapsed `NavigationSplitView` shows whichever column the selection
    /// points at, so launching with `.all` already selected opened the iPhone
    /// straight into Pane 2 with Pane 1 one back-tap away — backwards.
    /// `preferredCompactColumn` does not override it; the selection wins.
    ///
    /// Nil gets both platforms right without asking which one this is: iPhone
    /// starts on Pane 1 with nothing pushed, and the iPad and Mac detail column
    /// falls back to the unread scope below, so it isn't empty either. The only
    /// cost is that no sidebar row is highlighted until the first tap.
    @State private var selection: ArticleQuery.Scope?
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    /// Pane 1 is the root of the collapsed stack. Belt and braces alongside the
    /// nil launch selection — this alone was not enough.
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    @State private var sheet: Sheet?
    /// The detail column's stack, holding at most the open article's id. Owned
    /// here rather than inside Pane 2 so selecting a different feed can pop the
    /// reader, and so Pane 2 can watch pushes to track its sticky article.
    @State private var path: [String] = []

    /// One sheet slot rather than several `.sheet` modifiers — stacking those on
    /// one view is unreliable.
    ///
    /// `.account` is the launch case: with an empty Keychain the app is unusable
    /// until credentials exist, so `AccountView` comes up on its own and refuses
    /// to dismiss. `.settings` is the gear, and reaches the account section
    /// through Settings' own sheet.
    private enum Sheet: String, Identifiable {
        case account
        case settings
        var id: String { rawValue }
    }

    var body: some View {
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $compactColumn
        ) {
            FeedSidebarView(
                selection: $selection,
                isShowingSettings: Binding(
                    get: { sheet == .settings },
                    set: { sheet = $0 ? .settings : nil }
                )
            )
            // Roughly 30% of an iPad or Mac split, resizable where the platform
            // offers it.
            .navigationSplitViewColumnWidth(
                min: Metrics.sidebarMinWidth,
                ideal: Metrics.sidebarIdealWidth,
                max: Metrics.sidebarMaxWidth
            )
        } detail: {
            NavigationStack(path: $path) {
                ArticleListView(scope: selection ?? .all, path: $path)
            }
        }
        .navigationSplitViewStyle(.balanced)
        // Choosing a different feed or category while an article is open would
        // otherwise leave the reader on screen showing something from the old
        // scope.
        .onChange(of: selection) { path.removeAll() }
        // Pane 1 gets out of the way while an article is open and comes back
        // when the reader closes, so reading gets the whole window without the
        // sidebar having to be dismissed by hand.
        //
        // Driven from `path` rather than from the row tap, so every route into
        // the reader is covered — the next-article button and a scope change
        // popping the stack included. Collapsed iPhone ignores
        // `columnVisibility` entirely, which is the right answer there: the
        // stack already shows one pane at a time.
        .onChange(of: path) { _, path in
            withAnimation { columnVisibility = path.isEmpty ? .all : .detailOnly }
        }
        // The cache has just been emptied — an account removed, or a different
        // one signed in. Pane 3 is showing a snapshot of an article that no
        // longer exists and Pane 1's selection points at a feed that doesn't
        // either, so both go back to the launch state.
        .onChange(of: environment.cacheGeneration) {
            path.removeAll()
            selection = nil
        }
        // Removing the account leaves the app with nothing to show, which is the
        // same state a fresh install launches in. Assigning the one sheet slot
        // swaps Settings out for the sign-in sheet, which refuses to dismiss
        // while `needsAccount` is true.
        .onChange(of: environment.needsAccount) { _, needsAccount in
            if needsAccount { sheet = .account }
        }
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .account: AccountView()
                case .settings: SettingsSheet()
                }
            }
            // Repeated here on purpose. `preferredColorScheme` is a preference
            // travelling up to its host, and a sheet is hosted separately from
            // the window's root — with it set only in `PondscrollApp` the app
            // behind the sheet went dark and the sheet stayed light.
            .preferredColorScheme(environment.settings.theme.colorScheme)
        }
        .task {
            // Before the cache is read, not after: the fixture *is* the cache
            // for a seeded UI-test run, and a no-op for every other launch.
            await environment.seedUITestFixtureIfRequested()
            // Cache first, so the sidebar is populated before the network is
            // asked for anything.
            await environment.loadFromCache()
            environment.beginObservingCloudSettings()
            // After the observer, not before: on a device that has just adopted
            // another one's settings, this is what puts the icon it chose on the
            // home screen. A no-op when the icon is already the one stored.
            environment.applyAppIcon()
            guard !environment.isUITesting else { return }
            if environment.needsAccount {
                sheet = .account
            } else {
                await environment.refresh(userInitiated: false)
            }
        }
    }
}
