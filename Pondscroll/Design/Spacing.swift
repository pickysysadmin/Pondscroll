//
//  Spacing.swift
//  Pondscroll
//

import CoreGraphics

/// Layout constants, on a 4pt grid.
///
/// Used instead of literals so density can be tuned in one place.
nonisolated enum Spacing {
    /// Between tightly related elements, e.g. a feed name and its icon.
    static let tight: CGFloat = 4
    /// Between elements within a row.
    static let small: CGFloat = 8
    /// Between rows.
    static let medium: CGFloat = 12
    /// Row insets from the edge of a pane.
    static let large: CGFloat = 16
    /// Between date groups in the article list.
    static let section: CGFloat = 24
}

/// Fixed sizes that recur across panes.
nonisolated enum Metrics {
    /// Feed favicon in the sidebar and article rows.
    static let faviconSize: CGFloat = 20
    /// Corner radius on favicons and selection fills.
    static let cornerRadius: CGFloat = 4
    /// Minimum hit target for bar buttons.
    static let tapTarget: CGFloat = 44
    /// Sidebar width on iPad and Mac, roughly 30% of a typical split.
    static let sidebarIdealWidth: CGFloat = 280
    static let sidebarMinWidth: CGFloat = 220
    static let sidebarMaxWidth: CGFloat = 400
}
