//
//  GReaderDTOs.swift
//  Pondscroll
//

import Foundation

/// Feeds in the wild carry empty or junk URL strings, and a `URL` that fails to
/// parse would otherwise take down the decode for the whole payload. Every URL
/// field in this file goes through here and degrades to `nil` instead.
private extension KeyedDecodingContainer {
    nonisolated func decodeLenientURL(forKey key: Key) throws -> URL? {
        guard let string = try decodeIfPresent(String.self, forKey: key), !string.isEmpty else {
            return nil
        }
        return URL(string: string)
    }
}

// MARK: - subscription/list

nonisolated struct SubscriptionListDTO: Decodable, Sendable, Equatable {
    let subscriptions: [SubscriptionDTO]
}

nonisolated struct SubscriptionDTO: Decodable, Sendable, Equatable {
    /// `feed/2`.
    let id: String
    let title: String
    /// The feed's XML address.
    let url: URL?
    /// The site the feed belongs to.
    let htmlURL: URL?
    /// FreshRSS proxies favicons through `f.php?h=…`; absent for feeds it
    /// couldn't fetch an icon for.
    let iconURL: URL?
    let categories: [SubscriptionCategoryDTO]

    /// A feed can technically be filed under several categories. Pondscroll's
    /// sidebar is a single tree, so the first one wins.
    var primaryCategoryID: String? { categories.first?.id }

    private enum CodingKeys: String, CodingKey {
        case id, title, url, categories
        case htmlURL = "htmlUrl"
        case iconURL = "iconUrl"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        url = try container.decodeLenientURL(forKey: .url)
        htmlURL = try container.decodeLenientURL(forKey: .htmlURL)
        iconURL = try container.decodeLenientURL(forKey: .iconURL)
        categories = try container.decodeIfPresent([SubscriptionCategoryDTO].self, forKey: .categories) ?? []
    }
}

nonisolated struct SubscriptionCategoryDTO: Decodable, Sendable, Equatable {
    /// `user/-/label/Category 1`.
    let id: String
    let label: String
}

// MARK: - tag/list

nonisolated struct TagListDTO: Decodable, Sendable, Equatable {
    let tags: [TagDTO]
}

nonisolated struct TagDTO: Decodable, Sendable, Equatable {
    let id: String
    /// `"folder"` for categories; absent for the built-in state streams.
    let type: String?

    var stream: StreamID { StreamID(id) }
    /// Shaped like a label. **Not sufficient on its own** to decide what belongs
    /// in the sidebar — FreshRSS returns per-article user tags under exactly the
    /// same `user/-/label/…` shape, so filtering on this alone puts tags in the
    /// sidebar dressed as folders. Use `isFolder` for that.
    var isCategory: Bool { stream.isCategory }
    /// A real FreshRSS folder: label-shaped *and* declared `"folder"`. This is
    /// what `FeedCategory` is built from.
    var isFolder: Bool { isCategory && type == "folder" }
    /// Display name for a category tag, or `nil` if this isn't one.
    var name: String? { stream.categoryName }
}

// MARK: - unread-count

nonisolated struct UnreadCountsDTO: Decodable, Sendable, Equatable {
    /// The server's ceiling on counted items — anything at this value may be truncated.
    let max: Int
    let counts: [UnreadCountDTO]

    /// Unread total across every subscription, per the reading-list pseudo-stream.
    var readingListTotal: Int? {
        counts.first { $0.id == StreamID.readingList.rawValue }?.count
    }

    private enum CodingKeys: String, CodingKey {
        case max
        case counts = "unreadcounts"
    }
}

nonisolated struct UnreadCountDTO: Decodable, Sendable, Equatable {
    /// A feed, category or state stream id.
    let id: String
    let count: Int
    /// Microseconds since epoch, as a string because it overflows JS numbers.
    let newestItemTimestampUsec: String?

    var stream: StreamID { StreamID(id) }

    var newestItemDate: Date? {
        guard let usec = newestItemTimestampUsec, let value = Double(usec), value > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: value / 1_000_000)
    }
}

// MARK: - stream/items/ids

nonisolated struct ItemIDsDTO: Decodable, Sendable, Equatable {
    let itemRefs: [ItemRefDTO]
    /// Present only while more pages remain. Absence is the paging terminator.
    let continuation: String?

    /// Ids normalized to the long form the app stores.
    var canonicalIDs: [String] { itemRefs.compactMap { ItemIdentifier.canonical($0.id) } }

    private enum CodingKeys: String, CodingKey {
        case itemRefs, continuation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // An empty stream omits nothing on FreshRSS but other servers send `{}`,
        // so treat a missing array as empty rather than as a decode failure.
        itemRefs = try container.decodeIfPresent([ItemRefDTO].self, forKey: .itemRefs) ?? []
        continuation = try container.decodeIfPresent(String.self, forKey: .continuation)
    }

    init(itemRefs: [ItemRefDTO], continuation: String?) {
        self.itemRefs = itemRefs
        self.continuation = continuation
    }
}

nonisolated struct ItemRefDTO: Decodable, Sendable, Equatable {
    /// Decimal form.
    let id: String
}

// MARK: - stream/items/contents

nonisolated struct ItemsDTO: Decodable, Sendable, Equatable {
    let items: [ItemDTO]
}

nonisolated struct ItemDTO: Decodable, Sendable, Equatable {
    /// Long form: `tag:google.com,2005:reader/item/00065840df55c158`.
    let id: String
    let title: String?
    let author: String?
    /// The feed's own claim about when this was published. Display only.
    let publishedAt: Date
    /// Milliseconds since epoch, as a string because it overflows JS numbers.
    /// When the server discovered the item — the only monotonic timestamp in the
    /// API, and what every sync bound and retention decision runs on.
    let crawlTimeMsec: String?
    let origin: ItemOriginDTO
    /// Stream ids this item belongs to, plus the feed's own labels. Read and
    /// starred state are encoded here rather than as booleans.
    let categories: [String]
    let alternate: [ItemLinkDTO]
    let canonical: [ItemLinkDTO]
    /// GReader's spec field. FreshRSS populates `summary` instead.
    let content: ItemContentDTO?
    let summary: ItemContentDTO?

    /// The feed this item came from, as a stream id.
    var feedID: String { origin.streamId }

    /// `crawlTimeMsec` as a date, or `nil` if the server omitted it. FreshRSS
    /// always sends it; callers still need a fallback for servers that don't —
    /// see `Article.init(_:)`.
    ///
    /// Implausible values are rejected rather than stored. The newest crawl time
    /// in a scope becomes the Mark All Read cutoff, so a single far-future or
    /// non-finite row would win that comparison for the whole scope and reach
    /// `GReaderClient.markAllAsRead`, where an out-of-range `Int64` conversion
    /// traps — a crash `PendingOperationQueue`'s durability then replays on
    /// every launch.
    var crawledAt: Date? {
        guard let crawlTimeMsec, let msec = Double(crawlTimeMsec),
              msec.isFinite, msec > 0, msec < Self.latestPlausibleMsec else { return nil }
        return Date(timeIntervalSince1970: msec / 1000)
    }

    /// The crawl time to store: `crawlTimeMsec` where the server sent one,
    /// otherwise `publishedAt` — and never later than `now`.
    ///
    /// **The bound is the point.** `crawledAt` is already clamped to 1970…2200,
    /// but `publishedAt` is only clamped to that same range, and its upper half
    /// is entirely in the future. It is also a field the *publisher* controls:
    /// stock FreshRSS assigns `Entry::_date` as `$value > 1 ? $value : time()`,
    /// with no upper bound at all, so a feed can declare itself published in
    /// 2199 and have that stored verbatim.
    ///
    /// The newest `crawledAt` among unread articles in a scope becomes the Mark
    /// All Read cutoff (`SwiftDataStore.newestCrawledAt` sorts descending with a
    /// fetch limit of 1), so **one** such row wins the comparison for the whole
    /// scope, reaches `GReaderClient.markAllAsRead` as a future `ts`, and sweeps
    /// the account read server-side on every device. `min` with `now` closes
    /// that at the point the untrusted value enters, and `PendingOperationQueue`
    /// bounds the cutoff again where it is minted.
    ///
    /// Unreachable on FreshRSS, which emits `crawlTimeMsec` on every item in
    /// every version checked — but the fallback exists precisely for servers
    /// that don't, so it is live the moment one is used.
    func storedCrawledAt(now: Date = .now) -> Date {
        crawledAt ?? min(publishedAt, now)
    }

    /// Year 2200 in milliseconds: past any real crawl time, and well inside the
    /// range `Int64(seconds * 1_000_000_000)` can represent (which runs out in
    /// 2262).
    private static let latestPlausibleMsec = 7_258_118_400_000.0

    /// `seconds` pinned to a sane epoch range — non-finite becomes the epoch,
    /// and anything outside 1970...2200 is clamped to the nearest bound.
    private static func plausibleSeconds(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, 0), latestPlausibleMsec / 1000)
    }

    /// Body HTML, preferring `content` where a server sends both.
    ///
    /// **Bounded, and this is the only place it can be.** Everything downstream
    /// walks the body end to end — the reader's word count, the summarizer's
    /// scan, the store's search predicate — and the feed publisher chooses its
    /// length. Both mappings go through this property, so one cap covers what is
    /// persisted and what is displayed.
    ///
    /// The number is a backstop against a body chosen to be enormous, not an
    /// opinion about article length, so it sits far above anything a publisher
    /// sends in earnest. A megabyte turned out not to: three inline
    /// `data:` images — a photo essay, not an attack — reach 1.2 million
    /// characters on the images alone, and because this property feeds both
    /// mappings the truncation lands on the body that is persisted *and*
    /// rendered, cutting the article off mid-tag. Four is past that and still
    /// two orders of magnitude below the sizes #42 measured, and nothing
    /// downstream can act on more than the summarizer's budget (~3072 tokens,
    /// ~12 KB) either way.
    /// **Sanitized here, once, rather than at the render.** `HTMLSanitizer` was
    /// written for exactly this markup — its allow-list keeps the media elements
    /// "a feed legitimately embeds", `iframe` included — but until now it was
    /// only wired to `FullTextExtractor`, so it filtered the *extracted* body
    /// and never the feed's own. That left the default thing on screen
    /// unfiltered, and `style`, `class` and `id` with it: a `<style>` block in
    /// an item body can hide the reader's own headline and paint over the whole
    /// viewport, which `ReaderDocument`'s stylesheet comment already asserts
    /// cannot happen. It could, on this path.
    ///
    /// FreshRSS strips those elements server-side through SimplePie, which is
    /// why it had not been noticed — but that is someone else's allow-list, and
    /// the Google Reader protocol says nothing about sanitizing. A conforming
    /// server that relays the feed faithfully is enough.
    ///
    /// The cost sits here rather than in `ArticleReaderModel.bodyHTML` because
    /// that property is read from the view's `body`: filtering there would scan
    /// the whole article on every render, which is the defect #43 already fixed
    /// once. This runs per item per sync, off the main actor.
    ///
    /// It also repairs the truncation described above — a body cut mid-tag by
    /// the cap comes back out well-formed, since the filter re-serializes what
    /// it keeps.
    ///
    /// Bodies already in the store are not reached by this and never will be.
    /// `SyncEngine.fetchMissingBodies` asks the server only for ids it does not
    /// already hold, so an existing row is never re-fetched and `DTOMapping`
    /// never rewrites it; `CachePruner` only removes *read* rows past the
    /// retention cutoff, so an unread one is never dropped either. A body
    /// persisted before this filter existed keeps whatever the server sent, for
    /// as long as the row lives.
    ///
    /// No remediation pass ships for that, deliberately. Anything installed from
    /// the App Store starts with an empty store and has no such rows, so the
    /// only stores affected are ones that ran a build from before this filter
    /// landed — a set that shrinks to nothing and that a reinstall clears. See
    /// issue #55.
    var contentHTML: String {
        let clean = HTMLSanitizer.sanitize(cappedContentHTML)
        // The filter can end up a few characters longer than what it was given —
        // it emits void elements self-closing, so `<br>` comes back `<br />`.
        // Re-applying the cap keeps the ceiling the ceiling rather than "the
        // ceiling plus whatever normalising cost the markup happened to carry",
        // which is the property everything downstream is entitled to rely on.
        guard clean.utf8.count > Self.maximumContentCharacters else { return clean }
        return String(clean.prefix(Self.maximumContentCharacters))
    }

    /// The body as the server sent it, bounded but not yet filtered.
    ///
    /// Split out so the cap is applied *before* the filter — the sanitizer walks
    /// what it is given, and there is no reason to let a publisher choose how
    /// much of it runs — and so the cap can be tested for what it is, separately
    /// from what the filter then does to ordinary markup.
    var cappedContentHTML: String {
        let body = content?.content ?? summary?.content ?? ""
        // A native string knows its UTF-8 count without walking itself, and that
        // count is never below the character count — so the ordinary article
        // returns here having been measured rather than scanned.
        guard body.utf8.count > Self.maximumContentCharacters else { return body }
        return String(body.prefix(Self.maximumContentCharacters))
    }

    /// The cap on `contentHTML`, in characters.
    static let maximumContentCharacters = 4_000_000

    /// The article's own address. `alternate` is what every reader uses;
    /// `canonical` is the fallback FreshRSS also fills in.
    var url: URL? { (alternate.first ?? canonical.first)?.href }

    var isRead: Bool { categories.contains(StreamID.read.rawValue) }
    var isStarred: Bool { categories.contains(StreamID.starred.rawValue) }

    /// Category display names attached to this item, ignoring state streams.
    var categoryNames: [String] { categories.compactMap { StreamID($0).categoryName } }

    private enum CodingKeys: String, CodingKey {
        case id, title, author, published, origin, categories
        case alternate, canonical, content, summary
        case crawlTimeMsec
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        // Seconds since epoch, as a JSON number. Clamped rather than trusted: it
        // is non-optional, so there is nothing to fall back to, and a non-finite
        // or absurd value would poison every sort, grouping and retention
        // comparison it takes part in.
        let published = try container.decode(Double.self, forKey: .published)
        publishedAt = Date(timeIntervalSince1970: Self.plausibleSeconds(published))
        // A string in the Google Reader lineage and on FreshRSS, but the
        // protocol never said so, and a server sending it unquoted is not
        // malformed JSON — it is a different reading of an underspecified
        // field. Decoded strictly, one such item throws for the whole
        // `ItemsDTO`, so a single row takes down the sync for every article in
        // its batch. Accepting a number costs a second `try?` and loses
        // nothing: `crawledAt` re-parses and range-checks the result either way.
        if let text = try? container.decodeIfPresent(String.self, forKey: .crawlTimeMsec) {
            crawlTimeMsec = text
        } else if let number = try? container.decodeIfPresent(Double.self, forKey: .crawlTimeMsec) {
            // Formatted without an exponent or a fraction, because `crawledAt`
            // parses this back with `Double(_:)` and then compares it against a
            // millisecond bound.
            crawlTimeMsec = String(format: "%.0f", number)
        } else {
            crawlTimeMsec = nil
        }
        origin = try container.decode(ItemOriginDTO.self, forKey: .origin)
        categories = try container.decodeIfPresent([String].self, forKey: .categories) ?? []
        alternate = try container.decodeIfPresent([ItemLinkDTO].self, forKey: .alternate) ?? []
        canonical = try container.decodeIfPresent([ItemLinkDTO].self, forKey: .canonical) ?? []
        content = try container.decodeIfPresent(ItemContentDTO.self, forKey: .content)
        summary = try container.decodeIfPresent(ItemContentDTO.self, forKey: .summary)
    }
}

nonisolated struct ItemOriginDTO: Decodable, Sendable, Equatable {
    /// `feed/4`.
    let streamId: String
    let title: String?
    let htmlURL: URL?

    private enum CodingKeys: String, CodingKey {
        case streamId, title
        case htmlURL = "htmlUrl"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        streamId = try container.decode(String.self, forKey: .streamId)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        htmlURL = try container.decodeLenientURL(forKey: .htmlURL)
    }
}

nonisolated struct ItemLinkDTO: Decodable, Sendable, Equatable {
    let href: URL?

    private enum CodingKeys: String, CodingKey {
        case href
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        href = try container.decodeLenientURL(forKey: .href)
    }
}

nonisolated struct ItemContentDTO: Decodable, Sendable, Equatable {
    let content: String
}

// MARK: - user-info

nonisolated struct UserInfoDTO: Decodable, Sendable, Equatable {
    let userId: String
    let userName: String
    let userEmail: String?
}
