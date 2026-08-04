//
//  PondscrollApp.swift
//  Pondscroll
//
//  Created by Eric Schewe on 2026-08-01.
//

import SwiftUI

@main
struct PondscrollApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 800)
        #endif
    }
}
