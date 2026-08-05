//
//  PondscrollApp.swift
//  Pondscroll
//
//  Created by Eric Schewe on 2026-08-01.
//

import SwiftUI

@main
struct PondscrollApp: App {

    /// Built once, at launch. `AppEnvironment` owns the one `ModelContainer`
    /// and the one `SwiftDataStore` over it; the sync engine, the pending
    /// operation queue and the cache pruner all hang off that same store.
    ///
    /// Deliberately not `.modelContainer(_:)`. Nothing in Pondscroll reads a
    /// `ModelContext` from the environment — views go through the store
    /// protocols, so installing the container into SwiftUI would only offer a
    /// way around the seam.
    @State private var environment = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(environment)
                // One `preferredColorScheme` is the whole theme feature: the
                // reader's CSS follows `\.colorScheme`, so the web view comes
                // along with no reader-side change.
                //
                // It sits here rather than inside `RootView` because
                // `preferredColorScheme` is a *preference*: it travels up to
                // whatever is hosting the view, and a sheet is hosted
                // separately. Applied inside `RootView` the app behind the
                // Settings sheet changed theme and the sheet itself didn't.
                .preferredColorScheme(environment.settings.theme.colorScheme)
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 800)
        #endif

        #if os(macOS)
        // ⌘, and the Pondscroll ▸ Settings… menu item, both for free. The
        // sidebar draws no gear on macOS: `ToolbarItem(placement: .navigation)`
        // resolves into the unified window toolbar next to Pane 2's title, and
        // a `Settings` scene sidesteps the placement question entirely.
        //
        // The environment has to be handed over explicitly — a second scene
        // doesn't inherit the `WindowGroup`'s.
        Settings {
            SettingsView()
                .environment(environment)
                .preferredColorScheme(environment.settings.theme.colorScheme)
                .frame(minWidth: 520, minHeight: 560)
        }
        #endif
    }
}
