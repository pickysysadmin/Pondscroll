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
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 800)
        #endif
    }
}
