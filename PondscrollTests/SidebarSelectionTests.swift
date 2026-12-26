//
//  SidebarSelectionTests.swift
//  PondscrollTests
//

import SwiftUI
import Testing
@testable import Pondscroll
#if os(macOS)
import AppKit
#endif

/// Text on the sidebar's focused selection (#129). `PondscrollUITests` has the
/// iPad's half, measured from the screen.
@Suite("The sidebar's focused selection")
struct SidebarSelectionTests {

    private static func contrast(_ a: Color.Resolved, _ b: Color.Resolved) -> Float {
        let luminances = [a, b].map { 0.2126 * $0.linearRed + 0.7152 * $0.linearGreen + 0.0722 * $0.linearBlue }
        return (luminances.max()! + 0.05) / (luminances.min()! + 0.05)
    }

    /// A Mac's accent color can be anything, so any fill has to work.
    @Test("Text reaches 4.5:1 on any fill, and is white on the default one (#129)")
    func readableOnAnyFill() {
        let environment = EnvironmentValues()
        for red in stride(from: 0.0, through: 1, by: 0.1) {
            for green in stride(from: 0.0, through: 1, by: 0.1) {
                for blue in stride(from: 0.0, through: 1, by: 0.1) {
                    let fill = Color(red: red, green: green, blue: blue).resolve(in: environment)
                    let text = SidebarRowStyle.readable(on: fill).resolve(in: environment)
                    #expect(Self.contrast(text, fill) >= 4.5, "on \(red), \(green), \(blue)")
                }
            }
        }
        #if os(iOS)
        #expect(SidebarRowStyle.readable(on: Palette.focusedSelection.resolve(in: environment)) == .white)
        #endif
    }

    @Test("Only the focused selection changes a row's colors (#129)", arguments: [ColorScheme.light, .dark])
    func onlyTheFocusedSelection(_ scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let style = SidebarRowStyle(color: Palette.secondaryText)
        #expect(style.resolve(in: environment) == Palette.secondaryText)

        environment.backgroundProminence = .increased
        let text = style.resolve(in: environment).resolve(in: environment)
        #expect(Self.contrast(text, Palette.focusedSelection.resolve(in: environment)) >= 4.5)
    }

    #if os(macOS)
    enum Row: CaseIterable { case unread, category, feed }

    /// The real sidebar, drawn with its selected row focused. The Mac's UI tests
    /// need someone at the machine, so this is what guards the row's fill and
    /// what's drawn on it there from day to day.
    @Test("The Mac's selected row is drawn in the readable colors (#129)",
          arguments: [NSAppearance.Name.aqua, .darkAqua], Row.allCases)
    func macRow(_ appearance: NSAppearance.Name, _ kind: Row) async throws {
        let suite = "ca.pickysysadmin.Pondscroll.sidebarSelectionTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let environment = AppEnvironment(
            credentialStore: InMemoryCredentialStore(nil),
            defaults: defaults,
            inMemory: true,
            serviceKeys: InMemoryServiceKeyStore(),
            summarizer: FakeSummarizer()
        )
        await UITestFixture.seed(into: environment.store)
        await environment.sidebar.load()

        let category = try #require(environment.sidebar.categories.first { !$0.feeds.isEmpty })
        // `pieces` counts what's drawn: the title and count, and the chevron or
        // the feed's icon before them.
        let (scope, pieces): (ArticleQuery.Scope, Int) = switch kind {
        case .unread: (.all, 2)
        case .category: (.category(category.id), 3)
        case .feed: (.feed(try #require(category.feeds.first).id), 3)
        }

        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: NavigationSplitView {
            FeedSidebarView(selection: .constant(scope), isShowingSettings: .constant(false))
                .navigationSplitViewColumnWidth(300)
        } detail: { Color.clear }.environment(environment))
        window.orderFrontRegardless()
        defer { window.close() }

        var selected: NSTableRowView?
        for _ in 0..<50 where selected == nil {
            try await Task.sleep(for: .milliseconds(100))
            selected = Self.rows(in: try #require(window.contentView)).first(where: \.isSelected)
        }
        let row = try #require(selected, "no selected row")
        // What AppKit sets when the list has the keyboard focus.
        row.isEmphasized = true
        try await Task.sleep(for: .milliseconds(500))

        let bitmap = try #require(row.bitmapImageRepForCachingDisplay(in: row.bounds))
        row.cacheDisplay(in: row.bounds, to: bitmap)
        // The bitmap holds the window's own components, though it labels them as
        // calibrated RGB, which made white on this blue 4.2:1 instead of 5.4:1.
        let space = window.colorSpace ?? .displayP3
        func color(_ x: Int, _ y: Int) -> Color.Resolved? {
            guard let pixel = bitmap.colorAt(x: x, y: y) else { return nil }
            var components = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent, 1]
            return Self.resolved(NSColor(colorSpace: space, components: &components, count: 4))
        }
        let scale = Double(bitmap.pixelsWide) / row.bounds.width
        let middle = bitmap.pixelsHigh / 2
        // Just inside the selection's leading edge, before anything is drawn.
        let inset = Int(13 * scale)
        let fill = try #require(color(inset, middle))

        // The best contrast in each run of columns with something drawn in them.
        // Six points apart is a new piece: more than the space between words.
        var contrasts: [Float] = []
        var lastInk = -bitmap.pixelsWide
        for x in inset..<bitmap.pixelsWide - inset {
            let best = (middle / 2..<middle * 3 / 2)
                .compactMap { color(x, $0) }.map { Self.contrast($0, fill) }.max() ?? 1
            guard best > 1.1 else { continue }
            if Double(x - lastInk) > 6 * scale {
                contrasts.append(best)
            } else {
                contrasts[contrasts.count - 1] = max(contrasts[contrasts.count - 1], best)
            }
            lastInk = x
        }
        #expect(contrasts.count == pieces, "\(contrasts) on \(fill)")
        // The feed's icon has a tile of its own, so it isn't on the fill.
        for contrast in kind == .feed ? contrasts.dropFirst() : contrasts[...] {
            #expect(contrast >= 4.5, "\(contrasts) on \(fill)")
        }
    }

    private static func rows(in view: NSView) -> [NSTableRowView] {
        (view as? NSTableRowView).map { [$0] } ?? view.subviews.flatMap(rows)
    }

    private static func resolved(_ color: NSColor) -> Color.Resolved {
        Color(nsColor: color).resolve(in: EnvironmentValues())
    }
    #endif
}
