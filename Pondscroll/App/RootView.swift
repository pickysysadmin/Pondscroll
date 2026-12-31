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
    /// Watched for two things: the moment the reading session ends and the
    /// unsent read state has to go to the server (see `BackgroundPush`), and
    /// the return that catches up on work held back for issue #77.
    @Environment(\.scenePhase) private var scenePhase
    /// Issue #77. Handed to `AppEnvironment`, which decides what to hold back.
    @Environment(\.systemPrefersReducedResourceUsage) private var prefersReducedResourceUsage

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
    /// The scope a restore is on its way to assigning, held until the `onChange`
    /// it belongs to has run.
    ///
    /// Load-bearing, and a token rather than a bool. Assigning `selection` fires
    /// the `onChange` below, which empties `path` so a scope change can't leave
    /// the reader showing an article from the old scope — that would erase the
    /// second half of a restore. `onChange` runs on the next view update rather
    /// than at the assignment, so a flag cleared when `restoreSession()` returns
    /// might be cleared before the handler ever sees it; a token consumed by the
    /// handler is correct whenever it runs.
    @State private var restoringScope: ArticleQuery.Scope?
    /// The article a restore wants pushed, handed to Pane 2 to push rather than
    /// pushed from here.
    ///
    /// **Assigning `path` at launch does not reliably work**, and the way it
    /// fails is silent: `navigationDestination(for:)` is declared inside
    /// `ArticleListView`, a collapsed split view doesn't build its detail column
    /// until the selection points at it, and a path element with no destination
    /// registered for its type is dropped — with a console line and no reader.
    /// It restored on an unloaded machine and not on a busy one, which is the
    /// worst shape a bug can have. Pane 2 pushing it from its own `task` is
    /// ordered by construction: the view is on screen, so its destination is.
    @State private var pendingArticleID: String?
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
                ArticleListView(
                    scope: selection ?? .all,
                    path: $path,
                    pendingArticleID: $pendingArticleID
                )
            }
        }
        .navigationSplitViewStyle(.balanced)
        // A left-edge swipe only reaches `path` once the pop has settled,
        // and the `onChange(of: path)` reveal below waits a further 0.25s on
        // top of that (#125). Asked for as the finger lifts instead, Pane 1 is
        // back the moment the pop ends.
        //
        // Not animated, because it can't be. After an interactive pop the
        // split view puts the column back in one frame: a `columnVisibility`
        // change made at any point lands unanimated, and so does
        // `UISplitViewController.show(.primary)` made during the pop. Only a
        // `show(.primary)` made after the pop's transition has completed
        // slides — strictly after Pane 2 settles, never alongside it. Eric
        // chose the prompt pop over that late slide (frame-by-frame screen
        // recordings, iPad Pro 13-inch simulator, iOS 27.2; confirmed on an
        // iPad Air).
        //
        // Set here, on the split view, and not on the detail `NavigationStack`:
        // from there it never reached the pushed reader (nil in the
        // representable's `context.environment`, iPad simulator, iOS 27.2).
        .environment(\.interactivePopWillComplete, InteractivePopAction {
            columnVisibility = .all
        })
        // Choosing a different feed or category while an article is open would
        // otherwise leave the reader on screen showing something from the old
        // scope.
        .onChange(of: selection) { _, selection in
            // The restore's own assignment, arriving here as if the user had
            // made it. Consumed rather than ignored, so only the one change it
            // was set for is let through.
            if let restoringScope, restoringScope == selection {
                self.restoringScope = nil
                return
            }
            path.removeAll()
            environment.readingSession.setScope(selection)
        }
        // Pane 1 gets out of the way while an article is open and comes back
        // when the reader closes, so reading gets the whole window without the
        // sidebar having to be dismissed by hand.
        //
        // Driven from `path` rather than from the row tap, so every route into
        // the reader is covered — a relaunch restoring the open article and a
        // scope change popping the stack included. Collapsed iPhone ignores
        // `columnVisibility` entirely, which is the right answer there: the
        // stack already shows one pane at a time.
        .onChange(of: path) { _, path in
            // Delayed coming back, immediate going away. Closing the reader
            // pops Pane 3 and reveals Pane 1 on the same frame, and the two are
            // driven by different clocks — `UISplitViewController` animates the
            // column on its own curve while SwiftUI animates the pop on this one
            // — so on an iPad, where the column is wide enough to notice, Pane 1
            // arrived in a single jump partway through the pop. Waiting for the
            // pop to settle leaves one animation on screen at a time. Opening
            // needs no delay: nothing else is moving when the reader appears.
            withAnimation(.smooth(duration: 0.3).delay(path.isEmpty ? 0.25 : 0)) {
                columnVisibility = path.isEmpty ? .all : .detailOnly
            }
            // Written from `path` for the same reason the column visibility is:
            // every route into and out of the reader moves it, swipe-back and a
            // relaunch's restore included, and none of them is a single tap to
            // hang this on.
            environment.readingSession.setOpenArticleID(path.last)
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
        // Issue #69. Marking read is local-first, so leaving the app is the last
        // moment Pondscroll gets to tell the server what was read before the
        // other device is asked about it. Held here rather than in Pane 2 or
        // Pane 3 because it is a property of the app being closed, not of
        // whichever pane happened to be on screen when it was.
        .onChange(of: scenePhase) { _, phase in
            guard BackgroundPush.endsTheSession(phase) else { return }
            BackgroundPush.run { await environment.pushPendingChanges() }
        }
        // Issue #77. Recorded only; clearing it starts nothing by itself.
        .onChange(of: prefersReducedResourceUsage) { _, reduced in
            environment.prefersReducedResourceUsage = reduced
        }
        // Coming back is what runs the launch sync and favicon backfill that
        // reduced resource usage held back — see `catchUpOnDeferredWork` for
        // why it waits for this rather than for the preference to clear.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                // First, so anything caught up on runs against the right account.
                await environment.reconcileCloudAccount()
                await environment.catchUpOnDeferredWork()
            }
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
            // First, so the favicon backfill in `loadFromCache` and the launch
            // sync below both see it.
            environment.prefersReducedResourceUsage = prefersReducedResourceUsage
            // Before the cache is read, not after: the fixture *is* the cache
            // for a seeded UI-test run, and a no-op for every other launch.
            await environment.seedUITestFixtureIfRequested()
            // Cache first, so the sidebar is populated before the network is
            // asked for anything.
            await environment.loadFromCache()
            // After the cache, because the article the reader is being put back
            // on has to be looked up in it.
            await restoreSession()
            environment.beginObservingCloudSettings()
            // Before the check below, so an account that arrived or left while
            // the app was closed decides what comes up.
            await environment.reconcileCloudAccount()
            // A no-op when the icon is already the one stored.
            environment.applyAppIcon()
            await environment.purgeSharedSessionLeftovers()
            guard !environment.isUITesting || environment.showsAccountSheetUnderUITesting else { return }
            if environment.needsAccount {
                sheet = .account
            } else {
                await environment.refresh(userInitiated: false)
            }
        }
    }

    // MARK: - Restoring

    /// Puts back what was on screen when the app last went away.
    ///
    /// **This is what Issue 32 was actually asking for.** iOS suspends a
    /// backgrounded app and kills it whenever it wants the memory, so switching
    /// to another app and back is a cold launch often enough to matter — and a
    /// cold launch lands on the launch state, out of the article, with the row
    /// now marked read and filtered out of the unread list. Every piece of that
    /// is recoverable: the scope and the article id are written down as they
    /// change, the scroll offset is in the cache, and opening the article again
    /// is what makes `ArticleListModel` treat it as sticky.
    ///
    /// Order matters and is held by `restoringScope` rather than by luck: the
    /// selection is assigned first so Pane 2 is pointed at the right scope, and
    /// the token is what stops that assignment from emptying the stack the last
    /// line fills.
    private func restoreSession() async {
        let session = environment.readingSession.load()

        if let scope = session.scope {
            restoringScope = scope
            selection = scope
        }

        guard let id = session.openArticleID else { return }
        // The article may have aged out since — retention runs at the end of
        // every sync — and a reader pushed onto an id that is no longer cached
        // shows "That article is no longer in the cache" instead of an article.
        // Forgetting it here means the next launch doesn't try again.
        // `try?` on a call that already returns an optional flattens, so this is
        // one test for both "it threw" and "there is no such article".
        guard (try? await environment.store.article(id: id)) != nil else {
            environment.readingSession.setOpenArticleID(nil)
            return
        }
        // Issue #124. Hidden here, ahead of the push, rather than left to
        // `onChange(of: path)`. Pane 2 pushes this id from its own `onChange`,
        // and the visibility change that handler then makes lands in the same
        // frame as the push — the split view's navigation is updated twice and
        // the Mac logs "NavigationRequestObserver tried to update multiple times
        // per frame". Already `.detailOnly` by then, the handler's write is no
        // change at all. A tap doesn't need this: it pushes outside any
        // `onChange`, so the two updates fall in different frames.
        columnVisibility = .detailOnly
        pendingArticleID = id
    }
}
