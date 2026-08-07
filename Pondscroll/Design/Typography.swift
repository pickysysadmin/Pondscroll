//
//  Typography.swift
//  Pondscroll
//

import SwiftUI

/// A font family the user can pick, for either pane that offers the choice.
///
/// System families only, per the plan — no bundled fonts to license, ship or
/// keep in step with Dynamic Type. Each maps to a `Font.Design` for the native
/// chrome of Pane 2 and to a CSS stack the reader's web view can resolve
/// without a network fetch.
///
/// Was `ReaderFontFamily`, and lived beside `ReaderDocument`, while the reader
/// was the only pane with a font setting. Chunk 11 gave Pane 2 its own, over
/// the same four cases, so the type moved here and lost the prefix. The two
/// panes still store their choices separately — one enum, two settings.
nonisolated enum AppFontFamily: String, CaseIterable, Identifiable, Sendable {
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

    /// What `Font.system` draws Pane 2 with.
    var design: Font.Design {
        switch self {
        case .system: .default
        case .serif: .serif
        case .rounded: .rounded
        case .monospaced: .monospaced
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

/// Type scale for app chrome that the user doesn't configure — the feed
/// sidebar and the reader's header.
///
/// All roles are built from `Font.system` with a text style, so Dynamic Type
/// scaling comes for free. The article list's scale and the article body's are
/// both user configurable and live elsewhere: `ListTypography` below, and
/// `ReaderTypography` with the reader.
nonisolated enum Typography {

    // MARK: Sidebar (Pane 1)

    /// The FreshRSS host at the top of the sidebar.
    static let serverName = Font.system(.largeTitle, weight: .bold)
    /// "Today at 11:16" beneath the host.
    static let syncStatus = Font.system(.subheadline)
    /// "Unread", "Feeds" — section labels.
    static let sidebarSection = Font.system(.title3, weight: .semibold)
    /// Category names.
    static let categoryName = Font.system(.body)
    /// Feed names nested under a category.
    static let feedName = Font.system(.body)
    /// Unread counts, right-aligned.
    static let unreadCount = Font.system(.body)
    /// "1.0 (2)" in the sidebar's bottom-left corner. The smallest role in the
    /// scale on purpose — it's a build stamp for testers, not navigation.
    static let versionStamp = Font.system(.caption)

    // MARK: Reader (Pane 3)
    //
    // Header chrome only. The article *body* is rendered by WebKit from
    // `ReaderDocument`'s CSS and sized by `AppSettings` — it doesn't see
    // these, and it doesn't see Dynamic Type either, which is why its size is a
    // user setting in the first place.

    /// Publish date and time above the reader's headline.
    static let readerDate = Font.system(.caption)
    /// The headline in the reader.
    static let readerTitle = Font.system(.title, weight: .bold)
    /// Author and source beneath the headline.
    static let readerByline = Font.system(.subheadline)

    /// The Apple Intelligence summary. Native SwiftUI rather than WebKit, so
    /// unlike the article body it *does* follow Dynamic Type — a few sentences
    /// of chrome-adjacent text, not a document the reader's font setting owns.
    static let summaryBody = Font.system(.body)
}

// MARK: - Article list (Pane 2)

/// The article list's type scale, derived from the size and family the user
/// chose for Pane 2.
///
/// Pane 2's roles were fixed `Font.system(.textStyle)` constants on
/// `Typography` until Chunk 11. They are computed from a base size now because
/// the pane has its own controls — deliberately its own, and not the reader's:
/// a dense list and a long article are read differently, and Reeder keeps them
/// apart for the same reason.
///
/// **Offsets from the base, not multiples of it.** The shipped scale is the one
/// the text styles gave (body 17, title3 20, subheadline 15, caption 12), so
/// each role is that distance from the base and keeps it at every size. Scaling
/// by ratio instead would take the list title from 34 to 56 at the top of the
/// range and swamp the rows it heads.
nonisolated struct ListTypography: Equatable, Sendable {

    var fontSize: Double
    var family: AppFontFamily

    /// Dynamic Type's multiplier for this environment, which the caller reads
    /// with `@ScaledMetric`.
    ///
    /// A `Font.system(size:)` is a fixed size and ignores Dynamic Type outright.
    /// Folding the scale in here is what keeps the accessibility sizes working
    /// on a pane that now has a size setting of its own: the two compose, and
    /// neither one cancels the other.
    var dynamicTypeScale: Double = 1

    static let `default` = ListTypography(fontSize: AppSettings.defaultListFontSize, family: .system)

    private func font(_ offset: Double, _ weight: Font.Weight = .regular) -> Font {
        .system(size: (fontSize + offset) * dynamicTypeScale, weight: weight, design: family.design)
    }

    /// What the grey metadata roles measure at the default size, and how much
    /// of the user's adjustment they take from there.
    ///
    /// The offsets above hold every role a fixed distance from the base, which
    /// is right for the headline and wrong for the labels beside it: the source,
    /// time and date header reach 7pt at the bottom of the range, which is
    /// unreadable and buys nothing, because shrinking *them* is not what fits a
    /// long title on one line. They follow at a quarter of the rate instead, so
    /// a user reaching for smaller text gets shorter headlines with the chrome
    /// around them intact — 10.75pt at size 12, 14.75pt at size 28.
    ///
    /// A quarter and not a third because 0.25 is exact in binary: the sizes come
    /// out as round numbers a test can compare a `Font` against.
    private static let metadataSize: Double = AppSettings.defaultListFontSize - 5
    private static let metadataRate: Double = 0.25

    private func metadataFont(_ weight: Font.Weight = .regular) -> Font {
        let size = Self.metadataSize
            + (fontSize - AppSettings.defaultListFontSize) * Self.metadataRate
        return .system(size: size * dynamicTypeScale, weight: weight, design: family.design)
    }

    /// The selected category or feed name at the top of the list.
    var listTitle: Font { font(17, .bold) }
    /// "6 Unread Items" beneath the list title.
    var listSubtitle: Font { font(-2) }
    /// "TODAY", "MONDAY, JULY 13, 2026" — date group headers.
    var dateHeader: Font { metadataFont(.semibold) }
    /// Source name above an article title, rendered uppercase.
    var articleSource: Font { metadataFont() }
    /// Publish time, right-aligned on the article row.
    var articleTime: Font { metadataFont() }
    /// The article headline in the list.
    var articleTitle: Font { font(3) }
}
