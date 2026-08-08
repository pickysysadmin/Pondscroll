//
//  Models.swift
//  Pondscroll
//

import Foundation
import SwiftData

// Every model is `nonisolated`. The project builds with
// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, which would otherwise pin these
// to the main actor and make them unreachable from the `@ModelActor` store that
// owns them. See `SwiftDataStore`.

// MARK: - FeedCategory

/// A FreshRSS folder, as shown in Pane 1.
///
/// Built only from `tag/list` entries whose `type` is `"folder"` — see
/// `TagDTO.isFolder` for why the id shape alone isn't enough.
@Model
nonisolated final class FeedCategory {
    #Unique<FeedCategory>([\.id])

    /// `user/-/label/Technology`.
    var id: String
    /// Display name, unescaped.
    var name: String
    /// Sidebar disclosure state. Local only — the server has no concept of it,
    /// so a category refresh must preserve it.
    var isCollapsed: Bool
    /// Position in the server's `tag/list` payload. Pane 1 is free to ignore
    /// this and sort by name; it's kept so server order stays recoverable.
    var sortIndex: Int

    init(
        id: String,
        name: String,
        isCollapsed: Bool = false,
        sortIndex: Int = 0
    ) {
        self.id = id
        self.name = name
        self.isCollapsed = isCollapsed
        self.sortIndex = sortIndex
    }
}

// MARK: - Feed

/// One subscription.
@Model
nonisolated final class Feed {
    #Unique<Feed>([\.id])
    #Index<Feed>([\.categoryID])

    /// `feed/123`.
    var id: String
    var title: String
    /// The site the feed belongs to, for the Pane 3 source link.
    var siteURL: URL?
    /// The feed's own XML address.
    var feedURL: URL?
    /// Where the favicon lives. FreshRSS proxies it through `f.php?h=…`, and
    /// leaves it out entirely for feeds it couldn't fetch an icon for.
    var iconURL: URL?
    /// The downloaded favicon. Nil until Pane 1 fetches it — the GReader API
    /// only ever hands over a URL, never bytes.
    var iconData: Data?
    /// `FeedCategory.id`, or nil for a feed the server files nowhere.
    var categoryID: String?
    /// Position in the server's `subscription/list` payload.
    var sortIndex: Int

    init(
        id: String,
        title: String,
        siteURL: URL? = nil,
        feedURL: URL? = nil,
        iconURL: URL? = nil,
        iconData: Data? = nil,
        categoryID: String? = nil,
        sortIndex: Int = 0
    ) {
        self.id = id
        self.title = title
        self.siteURL = siteURL
        self.feedURL = feedURL
        self.iconURL = iconURL
        self.iconData = iconData
        self.categoryID = categoryID
        self.sortIndex = sortIndex
    }
}

// MARK: - Article

/// A cached article.
///
/// `publishedAt` and `crawledAt` are **not** interchangeable. `publishedAt` is
/// the feed's own claim and is display-only: Pane 2's date grouping and the
/// Pane 3 header, nothing else. `crawledAt` is when the server discovered the
/// article, and is the only monotonic timestamp the API offers — every sync
/// bound, every `mark-all-as-read` cutoff and every retention decision uses it.
/// Feeds routinely date posts months into the past or the future.
@Model
nonisolated final class Article {
    #Unique<Article>([\.id])
    #Index<Article>([\.feedID], [\.isRead], [\.publishedAt], [\.crawledAt])

    /// GReader long form: `tag:google.com,2005:reader/item/00065840df55c158`.
    /// Never the decimal form `stream/items/ids` returns — see `ItemIdentifier`.
    var id: String
    /// `Feed.id`.
    var feedID: String
    var title: String
    var author: String?
    /// The article's own address.
    var url: URL?
    /// Display only.
    var publishedAt: Date
    /// Sync and retention. Never display.
    var crawledAt: Date
    /// Body HTML as the feed supplied it.
    var contentHTML: String
    /// Readability output, once Chunk 8 has run. Survives a re-fetch of the
    /// article, since regenerating it is expensive.
    var extractedHTML: String?
    /// Apple Intelligence summary, cached per Chunk 9.
    var aiSummary: String?
    var isRead: Bool
    /// When this device marked it read. Informational — pruning goes by
    /// `crawledAt`, so an article read today can still age out.
    var readAt: Date?
    /// How far through the body this device had scrolled, 0…1, or nil for an
    /// article never opened — the same fraction `ReaderDocument.progressScript`
    /// measures for the meter, kept so a relaunch can scroll back to it.
    ///
    /// **Optional, which is what makes this a lightweight migration.** A new
    /// non-optional attribute with no default would need a `VersionedSchema` and
    /// a migration plan; an optional one lands on every existing row as nil.
    ///
    /// Device-local, deliberately. GReader has no concept to push this to, and
    /// nothing here is mirrored through iCloud: where you stopped reading on the
    /// phone in your hand is a property of that phone's screen and its scroll
    /// offset, not of the account.
    var readingProgress: Double?

    init(
        id: String,
        feedID: String,
        title: String,
        author: String? = nil,
        url: URL? = nil,
        publishedAt: Date,
        crawledAt: Date,
        contentHTML: String = "",
        extractedHTML: String? = nil,
        aiSummary: String? = nil,
        isRead: Bool = false,
        readAt: Date? = nil,
        readingProgress: Double? = nil
    ) {
        self.id = id
        self.feedID = feedID
        self.title = title
        self.author = author
        self.url = url
        self.publishedAt = publishedAt
        self.crawledAt = crawledAt
        self.contentHTML = contentHTML
        self.extractedHTML = extractedHTML
        self.aiSummary = aiSummary
        self.isRead = isRead
        self.readAt = readAt
        self.readingProgress = readingProgress
    }
}

// MARK: - PendingOperation

/// What a queued mutation does. Starring is dropped from the product, so read
/// state is the only thing that ever needs pushing.
nonisolated enum PendingOperationKind: String, Codable, Sendable, CaseIterable {
    case markRead
    case markUnread
    case markAllRead
}

/// A mutation made locally that the server hasn't acknowledged yet.
///
/// The model lives here so the schema is complete; the queue that drains it is
/// Chunk 3.
@Model
nonisolated final class PendingOperation {
    #Unique<PendingOperation>([\.id])

    var id: UUID
    /// Stored as a raw string rather than the enum so it stays predicable and
    /// survives a case being added later.
    var kindRawValue: String
    /// `Article.id`, for the single-article kinds. Nil for `markAllRead`.
    var targetID: String?
    /// The scope for `markAllRead`. Nil for the single-article kinds.
    var streamID: String?
    /// The cutoff `markAllRead` sends. This is the maximum `crawledAt` among
    /// the articles actually visible when the user tapped — never `.now`, which
    /// would also mark read anything the server ingested in the meantime.
    var beforeTimestamp: Date?
    var createdAt: Date

    var kind: PendingOperationKind? { PendingOperationKind(rawValue: kindRawValue) }

    init(
        id: UUID = UUID(),
        kind: PendingOperationKind,
        targetID: String? = nil,
        streamID: String? = nil,
        beforeTimestamp: Date? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.kindRawValue = kind.rawValue
        self.targetID = targetID
        self.streamID = streamID
        self.beforeTimestamp = beforeTimestamp
        self.createdAt = createdAt
    }
}

// MARK: - Schema

/// The one place the model list lives, so a container built for tests and a
/// container built for the app can't drift apart.
nonisolated enum PondscrollSchema {
    static var models: [any PersistentModel.Type] {
        [FeedCategory.self, Feed.self, Article.self, PendingOperation.self]
    }

    static func container(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: Schema(models), configurations: configuration)
    }
}
