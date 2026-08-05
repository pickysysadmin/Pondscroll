//
//  ReaderDocument.swift
//  Pondscroll
//

import Foundation

/// A body font the reader offers.
///
/// System families only, per the plan — no bundled fonts to license, ship or
/// keep in step with Dynamic Type. Each maps to a CSS stack the web view can
/// resolve without a network fetch.
nonisolated enum ReaderFontFamily: String, CaseIterable, Identifiable, Sendable {
    case system
    case serif
    case rounded
    case monospaced

    var id: String { rawValue }

    /// Short enough for a segmented picker on an iPhone.
    var displayName: String {
        switch self {
        case .system: "System"
        case .serif: "Serif"
        case .rounded: "Rounded"
        case .monospaced: "Mono"
        }
    }

    /// The CSS stack, `ui-*` generic first so the platform picks the real system
    /// face and the named fallbacks only matter if it doesn't.
    ///
    /// **No stack may contain a quote or a backslash.** These are interpolated
    /// into a JavaScript string literal by `ReaderDocument.styleScript`, and
    /// every family here is quote-free so that interpolation stays safe.
    /// `ReaderDocumentTests` pins it.
    var cssStack: String {
        switch self {
        case .system: "-apple-system, system-ui, sans-serif"
        case .serif: "ui-serif, Georgia, Times New Roman, serif"
        case .rounded: "ui-rounded, -apple-system, system-ui, sans-serif"
        case .monospaced: "ui-monospace, SFMono-Regular, Menlo, monospace"
        }
    }
}

/// The two body-type values the user controls, as one value.
///
/// Passed around together because the web view treats them as a unit: a change
/// to either one re-applies the same script.
nonisolated struct ReaderTypography: Sendable, Equatable {
    var fontSize: Double
    var family: ReaderFontFamily

    static let `default` = ReaderTypography(fontSize: 17, family: .system)
}

/// Builds the HTML document the reader loads, and the script that restyles it
/// in place.
///
/// Pure and `nonisolated` so the CSS can be tested without rendering anything —
/// a web view is the one part of this chunk a unit test can't assert on.
///
/// Two entry points rather than one because a typography change must **not**
/// reload the document: a reload drops the scroll position and re-requests every
/// image. The document carries the current values inline so the first paint is
/// already correct, and later changes go through `styleScript` against the same
/// CSS custom properties.
nonisolated enum ReaderDocument {

    /// The colors the CSS resolves to, mirroring `Palette` for the same roles.
    ///
    /// Duplicated as hex rather than read from `Palette` because CSS needs a
    /// literal and SwiftUI's `Color` has no cross-platform way to hand one over.
    /// If `Palette` moves, these move with it.
    struct Theme: Sendable, Equatable {
        let foreground: String
        let background: String
        let muted: String
        let accent: String
        let rule: String

        static let light = Theme(
            foreground: "#0D0D0D",
            background: "#FFFFFF",
            muted: "#737378",
            accent: "#D94026",
            rule: "#D9D9DE"
        )

        static let dark = Theme(
            foreground: "#EDEDED",
            background: "#171717",
            muted: "#949499",
            accent: "#ED5940",
            rule: "#333336"
        )

        static func of(isDark: Bool) -> Theme { isDark ? .dark : .light }
    }

    /// Wraps feed HTML in a full document. `body` is injected as-is — it is
    /// already HTML, and escaping it would render the markup as text.
    static func html(
        body: String,
        typography: ReaderTypography,
        isDark: Bool
    ) -> String {
        let theme = Theme.of(isDark: isDark)
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root {
          color-scheme: \(isDark ? "dark" : "light");
          --reader-font-size: \(size(typography.fontSize));
          --reader-font-family: \(typography.family.cssStack);
          --reader-fg: \(theme.foreground);
          --reader-bg: \(theme.background);
          --reader-muted: \(theme.muted);
          --reader-accent: \(theme.accent);
          --reader-rule: \(theme.rule);
        }
        html { -webkit-text-size-adjust: 100%; }
        body {
          margin: 0;
          padding: 16px 16px 32px;
          background: var(--reader-bg);
          color: var(--reader-fg);
          font-family: var(--reader-font-family);
          font-size: var(--reader-font-size);
          line-height: 1.55;
          overflow-wrap: anywhere;
          -webkit-font-smoothing: antialiased;
        }
        a { color: var(--reader-accent); }
        img, video, svg { max-width: 100%; height: auto; border-radius: 4px; }
        iframe { max-width: 100%; border: 0; }
        figure { margin: 1em 0; }
        figcaption { font-size: 0.85em; color: var(--reader-muted); }
        h1, h2, h3, h4 { line-height: 1.25; }
        blockquote {
          margin: 1em 0;
          padding-left: 1em;
          border-left: 3px solid var(--reader-rule);
          color: var(--reader-muted);
        }
        code, pre { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.9em; }
        pre { overflow-x: auto; padding: 0.75em; background: var(--reader-rule); border-radius: 6px; }
        table { display: block; overflow-x: auto; border-collapse: collapse; max-width: 100%; }
        td, th { border: 1px solid var(--reader-rule); padding: 0.4em 0.6em; }
        hr { border: 0; border-top: 1px solid var(--reader-rule); }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    /// Restyles an already-loaded document. Every property here is also written
    /// inline by `html`, so the two can never drift apart in what they set.
    static func styleScript(typography: ReaderTypography, isDark: Bool) -> String {
        let theme = Theme.of(isDark: isDark)
        let properties: [(String, String)] = [
            ("--reader-font-size", size(typography.fontSize)),
            ("--reader-font-family", typography.family.cssStack),
            ("--reader-fg", theme.foreground),
            ("--reader-bg", theme.background),
            ("--reader-muted", theme.muted),
            ("--reader-accent", theme.accent),
            ("--reader-rule", theme.rule)
        ]
        return properties
            .map { "document.documentElement.style.setProperty('\($0.0)', '\($0.1)');" }
            .joined(separator: "\n")
    }

    /// Whole points, so the CSS never carries a float's trailing noise.
    private static func size(_ points: Double) -> String {
        "\(Int(points.rounded()))px"
    }
}
