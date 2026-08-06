//
//  Typography.swift
//  Pondscroll
//

import SwiftUI

/// Type scale for app chrome — the feed sidebar and article list.
///
/// All roles are built from `Font.system` with a text style, so Dynamic Type
/// scaling comes for free. Article body typography is separate and user
/// configurable; it lives with the reader rather than here.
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

    // MARK: Article list (Pane 2)

    /// The selected category or feed name at the top of the list.
    static let listTitle = Font.system(.largeTitle, weight: .bold)
    /// "6 Unread Items" beneath the list title.
    static let listSubtitle = Font.system(.subheadline)
    /// "TODAY", "MONDAY, JULY 13, 2026" — date group headers.
    static let dateHeader = Font.system(.caption, weight: .semibold)
    /// Source name above an article title, rendered uppercase.
    static let articleSource = Font.system(.caption)
    /// Publish time, right-aligned on the article row.
    static let articleTime = Font.system(.caption)
    /// The article headline in the list.
    static let articleTitle = Font.system(.title3)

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
