//
//  Models.swift
//  Pondscroll
//

import Foundation
import SwiftData

// Every model is `nonisolated`. The project builds with
// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, which would otherwise pin these
// to the main actor and make them unreachable from the store actor that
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
    /// Body HTML as the feed supplied it, filtered by `HTMLSanitizer` on the way
    /// in — see `ItemDTO.contentHTML`, which also explains why a row written
    /// before that filter existed stays unfiltered forever.
    var contentHTML: String
    /// Readability output, once Chunk 8 has run. Survives a re-fetch of the
    /// article, since regenerating it is expensive.
    var extractedHTML: String?
    /// Apple Intelligence summary, cached per Chunk 9.
    var aiSummary: String?
    /// Which model wrote `aiSummary`, as `SummaryEngine.rawValue` (#76). Nil for
    /// one written before 1.0.3, when there was only the on-device model.
    /// Optional for the reason `readingProgress` gives below.
    var aiSummaryEngine: String?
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
        aiSummaryEngine: String? = nil,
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
        self.aiSummaryEngine = aiSummaryEngine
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

/// The shape as it stands, named so a later one can be migrated *to* rather
/// than inferred at.
///
/// **This version deliberately does nothing.** One version and no stages leaves
/// behaviour exactly as it was: SwiftData still infers, and every store that
/// opened before still opens. What it buys is that the *next* schema change is
/// a decision — a new `VersionedSchema` and a stage that says how rows get
/// there — instead of a silent bet that inference will cope.
///
/// It does not always cope, and the failure is not graceful. Inference handles
/// an added optional attribute and a removed one; a new **non-optional**
/// attribute fails the store open outright, with
/// `Cannot migrate store in-place: Validation error missing attribute values on
/// mandatory destination attribute`. `AppEnvironment` catches that and falls
/// back to an in-memory container, which means the app runs on a cache it
/// throws away at quit — permanently, since nothing retries the file — and the
/// only signal is a banner that `FeedSidebarView` suppresses whenever sync has
/// something to say. The store itself survives intact, which is the cruel part:
/// a user who "fixes" it by reinstalling destroys data that was still there.
///
/// `readingProgress` shipped before this type existed, additive and optional.
/// That was luck rather than design, and this type is what turns it into design.
///
/// **Frozen: this is what 1.0 to 1.0.2 wrote.** `Article` is a copy from before
/// `aiSummaryEngine`, because a version whose models have since changed matches
/// no store on anyone's device. The other three haven't changed, so they're the
/// live types; whoever changes one freezes a copy of it here first.
nonisolated enum PondscrollSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [FeedCategory.self, Feed.self, PondscrollSchemaV1.Article.self, PendingOperation.self]
    }

    @Model
    final class Article {
        #Unique<Article>([\.id])
        #Index<Article>([\.feedID], [\.isRead], [\.publishedAt], [\.crawledAt])

        var id: String
        var feedID: String
        var title: String
        var author: String?
        var url: URL?
        var publishedAt: Date
        var crawledAt: Date
        var contentHTML: String
        var extractedHTML: String?
        var aiSummary: String?
        var isRead: Bool
        var readAt: Date?
        var readingProgress: Double?

        init(id: String, feedID: String, title: String, publishedAt: Date, crawledAt: Date) {
            self.id = id
            self.feedID = feedID
            self.title = title
            self.publishedAt = publishedAt
            self.crawledAt = crawledAt
            self.contentHTML = ""
            self.isRead = false
        }
    }
}

/// 1.0.3 on: `Article.aiSummaryEngine` (#76).
nonisolated enum PondscrollSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [FeedCategory.self, Feed.self, Pondscroll.Article.self, PendingOperation.self]
    }
}

/// How to get from one `VersionedSchema` to the next.
///
/// Adding a version means adding it to `schemas` *and* adding the stage that
/// populates whatever the new shape requires; a version added without a stage is
/// the bet `PondscrollSchemaV1` describes. `SchemaMigrationTests` opens a store
/// each shipped shape wrote.
nonisolated enum PondscrollMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [PondscrollSchemaV1.self, PondscrollSchemaV2.self]
    }

    /// Lightweight: the new attribute is optional, and nil already means "the
    /// on-device model", the only one there was.
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: PondscrollSchemaV1.self, toVersion: PondscrollSchemaV2.self)]
    }
}

/// The one place the model list lives, so a container built for tests and a
/// container built for the app can't drift apart.
nonisolated enum PondscrollSchema {
    /// Delegated rather than duplicated: the versioned schema owns the list, so
    /// a model added to one is added to both.
    static var models: [any PersistentModel.Type] { PondscrollSchemaV2.models }

    static func container(inMemory: Bool = false) throws -> ModelContainer {
        try container(ModelConfiguration(isStoredInMemoryOnly: inMemory))
    }

    /// Split out so a test can open a file an older version wrote.
    static func container(_ configuration: ModelConfiguration) throws -> ModelContainer {
        return try ModelContainer(
            for: Schema(models),
            migrationPlan: PondscrollMigrationPlan.self,
            configurations: configuration
        )
    }
}
