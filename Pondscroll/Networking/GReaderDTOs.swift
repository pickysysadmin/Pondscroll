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
    var isCategory: Bool { stream.isCategory }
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
    let publishedAt: Date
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

    /// Body HTML, preferring `content` where a server sends both.
    var contentHTML: String { content?.content ?? summary?.content ?? "" }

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
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        // Seconds since epoch, as a JSON number.
        let published = try container.decode(Double.self, forKey: .published)
        publishedAt = Date(timeIntervalSince1970: published)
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
