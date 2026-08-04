//
//  RootView.swift
//  Pondscroll
//

import SwiftUI

/// Placeholder root. Chunk 4 replaces this with the adaptive `NavigationSplitView`
/// holding Pane 1 and Pane 2.
///
/// It renders the Design tokens rather than a bare "Hello, world" so the light
/// and dark palettes are verifiable from the first build.
struct RootView: View {
    var body: some View {
        VStack(spacing: Spacing.small) {
            Text("Pondscroll")
                .font(Typography.listTitle)
                .foregroundStyle(Palette.primaryText)

            Text("Foundation only — no feeds yet")
                .font(Typography.listSubtitle)
                .foregroundStyle(Palette.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .accessibilityIdentifier("root.placeholder")
    }
}

#Preview("Light") {
    RootView().preferredColorScheme(.light)
}

#Preview("Dark") {
    RootView().preferredColorScheme(.dark)
}
