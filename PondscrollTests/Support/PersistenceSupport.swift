//
//  PersistenceSupport.swift
//  PondscrollTests
//

import Foundation
import SwiftData
@testable import Pondscroll

/// A store backed by an in-memory container, fresh per test.
nonisolated func makeTestStore() throws -> SwiftDataStore {
    SwiftDataStore(modelContainer: try PondscrollSchema.container(inMemory: true))
}

extension SwiftDataStore {
    /// Ages the store back to before retention consumed `readAt`.
    ///
    /// There is no production path that produces a read article with no read
    /// timestamp any more, which is exactly why this exists: the rows are still
    /// out there in stores written by earlier builds, and the prune has to keep
    /// handling them. Reaching through `modelContext` is the only way to build
    /// the state, and it stays in the test target rather than becoming a method
    /// on the store that nothing ships to.
    func clearReadTimestamps() throws {
        for article in try modelContext.fetch(FetchDescriptor<Article>()) {
            article.readAt = nil
        }
        try modelContext.save()
    }
}

/// Builders for the DTOs the store ingests.
///
/// These go through JSON rather than a memberwise initializer because
/// `ItemDTO` and `SubscriptionDTO` only have a `Decodable` init — which is the
/// point. A test payload takes the same path a server response does, so a
/// decoding rule can't be right for the fixtures and wrong for the tests.
nonisolated enum Sample {

    /// A long-form item id from a small number, so tests can say "article 1"
    /// and still exercise the id normalization the store does.
    static func itemID(_ number: Int64) -> String {
        ItemIdentifier.long(fromDecimal: String(number))!
    }

    static func decimalItemID(_ number: Int64) -> String {
        String(number)
    }

    static func item(
        id: String,
        feedID: String = "feed/2",
        title: String = "Title",
        author: String? = nil,
        url: String? = nil,
        published: Date = Date(timeIntervalSince1970: 1_700_000_000),
        crawled: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        body: String = "body text",
        isRead: Bool = false,
        includeCrawlTime: Bool = true
    ) -> ItemDTO {
        var object: [String: Any] = [
            "id": id,
            "published": published.timeIntervalSince1970,
            "origin": ["streamId": feedID],
            "summary": ["content": body],
        ]
        object["title"] = title
        if let author { object["author"] = author }
        if let url { object["alternate"] = [["href": url]] }
        if includeCrawlTime, let crawled {
            object["crawlTimeMsec"] = String(Int64((crawled.timeIntervalSince1970 * 1000).rounded()))
        }

        var categories = [StreamID.readingList.rawValue]
        if isRead { categories.append(StreamID.read.rawValue) }
        object["categories"] = categories

        return decode(ItemDTO.self, from: object)
    }

    static func subscription(
        id: String,
        title: String = "Feed",
        categoryID: String? = nil,
        categoryLabel: String? = nil,
        feedURL: String? = "https://example.com/feed",
        siteURL: String? = "https://example.com",
        // The same host `FaviconLoaderTests` configures as the sync server, not
        // `example.com` — the loader fetches from the configured host and no
        // other, so an `example.com` default makes every favicon test that
        // forgets to pass `iconURL:` pass for the wrong reason: refused by the
        // host rule, indistinguishable from the download failing. That shape
        // silently disarmed six tests during audit run 4. Defaulting to a host
        // the rule *accepts* means such a test exercises the path and fails
        // honestly if the path breaks.
        iconURL: String? = "https://rss.pickysysadmin.ca/favicon.ico"
    ) -> SubscriptionDTO {
        var object: [String: Any] = ["id": id, "title": title]
        if let feedURL { object["url"] = feedURL }
        if let siteURL { object["htmlUrl"] = siteURL }
        if let iconURL { object["iconUrl"] = iconURL }
        if let categoryID {
            object["categories"] = [["id": categoryID, "label": categoryLabel ?? categoryID]]
        }
        return decode(SubscriptionDTO.self, from: object)
    }

    /// `TagDTO` has a synthesized memberwise init, so folders and user tags are
    /// built directly.
    static func folder(_ name: String) -> TagDTO {
        TagDTO(id: StreamID.category(name).rawValue, type: "folder")
    }

    /// A per-article user label. Same `user/-/label/…` shape as a folder — which
    /// is exactly why the shape can't be the filter.
    static func userTag(_ name: String) -> TagDTO {
        TagDTO(id: StreamID.category(name).rawValue, type: "tag")
    }

    private static func decode<T: Decodable>(_ type: T.Type, from object: [String: Any]) -> T {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return try! JSONDecoder().decode(type, from: data)
    }
}

/// Days relative to a fixed instant, so no test depends on the wall clock.
nonisolated enum TestDate {
    static let reference = Date(timeIntervalSince1970: 1_700_000_000)

    static func daysAgo(_ days: Double) -> Date {
        reference.addingTimeInterval(-days * 86_400)
    }

    static func daysAhead(_ days: Double) -> Date {
        reference.addingTimeInterval(days * 86_400)
    }
}
