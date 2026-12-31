//
//  GReaderDTOTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Decoding against responses recorded from the real dev instance.
@Suite("GReader response decoding")
struct GReaderDTOTests {

    private let decoder = JSONDecoder()

    // MARK: subscription/list

    @Test("Subscriptions decode with their category and icon")
    func subscriptionsDecode() throws {
        let list = try decoder.decode(
            SubscriptionListDTO.self,
            from: Fixture.data("subscription-list")
        )
        #expect(list.subscriptions.count == 3)

        let ars = list.subscriptions[0]
        #expect(ars.id == "feed/2")
        #expect(ars.title == "Ars Technica - All content")
        #expect(ars.url?.absoluteString == "https://feeds.arstechnica.com/arstechnica/index")
        #expect(ars.htmlURL?.absoluteString == "https://arstechnica.com/")
        #expect(ars.iconURL?.host() == "rss.pickysysadmin.ca")
        #expect(ars.primaryCategoryID == "user/-/label/Category 1")
    }

    @Test("A feed in a punctuated category keeps the name intact")
    func punctuatedCategoryNameSurvivesDecoding() throws {
        let list = try decoder.decode(
            SubscriptionListDTO.self,
            from: Fixture.data("subscription-list")
        )
        let bleeping = try #require(list.subscriptions.first { $0.id == "feed/4" })
        #expect(bleeping.categories.first?.label == "Category,2")
    }

    @Test("A feed without an icon decodes with a nil iconURL")
    func missingIconDecodesToNil() throws {
        // The dev instance has icons for every feed, so Pane 1's fallback path
        // has no live coverage — this synthetic payload is what stands in.
        let json = Data("""
        {"subscriptions":[{"id":"feed/9","title":"No Icon","url":"https://example.com/feed",
        "htmlUrl":"","categories":[]}]}
        """.utf8)
        let list = try decoder.decode(SubscriptionListDTO.self, from: json)

        #expect(list.subscriptions[0].iconURL == nil)
        // An empty string must degrade to nil rather than fail the whole decode.
        #expect(list.subscriptions[0].htmlURL == nil)
        #expect(list.subscriptions[0].primaryCategoryID == nil)
    }

    // MARK: tag/list

    @Test("Tags separate categories from state streams")
    func tagsDecode() throws {
        let list = try decoder.decode(TagListDTO.self, from: Fixture.data("tag-list"))
        let categories = list.tags.filter(\.isCategory)

        #expect(list.tags.count == 8)
        #expect(categories.count == 4)
        #expect(categories.compactMap(\.name).sorted()
                == ["Category 1", "Category&3", "Category,2", "Uncategorized"])
        #expect(categories.allSatisfy { $0.type == "folder" })
    }

    @Test("A label-shaped user tag is not a folder")
    func userTagsAreNotFolders() throws {
        // FreshRSS returns per-article user labels under exactly the same
        // `user/-/label/…` shape as folders, so the shape alone can't decide
        // what belongs in the sidebar. `isFolder` is what `FeedCategory` uses.
        let json = Data("""
        {"tags":[{"id":"user/-/label/News","type":"folder"},
        {"id":"user/-/label/Security","type":"tag"},
        {"id":"user/-/label/Untyped"}]}
        """.utf8)
        let list = try decoder.decode(TagListDTO.self, from: json)

        #expect(list.tags.filter(\.isCategory).count == 3)
        #expect(list.tags.filter(\.isFolder).compactMap(\.name) == ["News"])
    }

    @Test("The reading-list tag is not treated as a category")
    func readingListIsNotACategory() throws {
        let list = try decoder.decode(TagListDTO.self, from: Fixture.data("tag-list"))
        let readingList = try #require(list.tags.first { $0.id == StreamID.readingList.rawValue })
        #expect(!readingList.isCategory)
        #expect(readingList.type == nil)
    }

    // MARK: stream/items/ids

    @Test("An id page exposes its continuation")
    func itemIDsPageDecodes() throws {
        let page = try decoder.decode(ItemIDsDTO.self, from: Fixture.data("ids-page1"))
        #expect(page.itemRefs.count == 3)
        #expect(page.continuation == "1785885508354390")
        #expect(page.canonicalIDs.first == "tag:google.com,2005:reader/item/00065840df55c158")
    }

    @Test("A final page has no continuation")
    func finalPageHasNoContinuation() throws {
        // Absence of the key — not an empty string — is the paging terminator.
        let page = try decoder.decode(ItemIDsDTO.self, from: Fixture.data("ids-final"))
        #expect(page.itemRefs.count == 10)
        #expect(page.continuation == nil)
    }

    @Test("An empty stream decodes to no refs rather than failing")
    func emptyStreamDecodes() throws {
        let page = try decoder.decode(ItemIDsDTO.self, from: Fixture.data("ids-empty"))
        #expect(page.itemRefs.isEmpty)
        #expect(page.continuation == nil)
    }

    @Test("A response missing itemRefs entirely is treated as empty")
    func missingItemRefsIsEmpty() throws {
        let page = try decoder.decode(ItemIDsDTO.self, from: Data("{}".utf8))
        #expect(page.itemRefs.isEmpty)
    }

    // MARK: stream/items/contents

    @Test("Items decode with body, link, feed and publish date")
    func itemsDecode() throws {
        let items = try decoder.decode(ItemsDTO.self, from: Fixture.data("contents")).items
        #expect(items.count == 3)

        let first = items[0]
        #expect(first.id == "tag:google.com,2005:reader/item/00065840df55c158")
        #expect(first.title == "Phishing service spoofs RingCentral to steal Microsoft 365 accounts")
        #expect(first.author == "Bill Toulas")
        #expect(first.feedID == "feed/4")
        #expect(first.origin.title == "BleepingComputer")
        #expect(first.publishedAt == Date(timeIntervalSince1970: 1_785_879_936))
        #expect(first.url?.host() == "www.bleepingcomputer.com")
        #expect(first.contentHTML.hasPrefix("The Greatness phishing-as-a-service"))
    }

    @Test("crawlTimeMsec decodes to the date sync and retention run on")
    func crawlTimeDecodes() throws {
        // Milliseconds, and a string because the value overflows a JS number.
        // `published` is the feed's own claim and is display-only.
        let items = try decoder.decode(ItemsDTO.self, from: Fixture.data("contents")).items
        let first = items[0]

        #expect(first.crawlTimeMsec == "1785885508354")
        let crawled = try #require(first.crawledAt)
        #expect(abs(crawled.timeIntervalSince1970 - 1_785_885_508.354) < 0.001)
        // The two timestamps genuinely differ — one can't stand in for the other.
        #expect(crawled != first.publishedAt)
    }

    @Test("An item without crawlTimeMsec yields a nil crawledAt")
    func missingCrawlTimeIsNil() throws {
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001","published":1,
        "origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items
        #expect(items[0].crawlTimeMsec == nil)
        #expect(items[0].crawledAt == nil)
    }

    @Test(
        "An implausible crawlTimeMsec is rejected rather than stored",
        arguments: [
            // Year 57583. Passed the old `msec > 0` guard, became the newest
            // crawl time in its scope, and so became the Mark All Read cutoff.
            "1755000000000000",
            "inf",
            "Infinity",
            "1e400",
            "nan",
            "-1",
        ]
    )
    func implausibleCrawlTimeIsNil(_ msec: String) throws {
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001","published":1,
        "crawlTimeMsec":"\(msec)","origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items
        #expect(items[0].crawledAt == nil)
    }

    @Test("crawlTimeMsec sent as a JSON number decodes instead of failing the batch")
    func numericCrawlTimeDecodes() throws {
        // The field is a string on FreshRSS and in the lineage, but the protocol
        // never said so. Decoded strictly, one unquoted value threw for the whole
        // `ItemsDTO` — a single row taking down every article in its batch.
        let json = Data("""
        {"items":[
        {"id":"tag:google.com,2005:reader/item/0000000000000001","published":1,
        "crawlTimeMsec":1785885508354,"origin":{"streamId":"feed/1"}},
        {"id":"tag:google.com,2005:reader/item/0000000000000002","published":1,
        "crawlTimeMsec":"1785885508354","origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items
        #expect(items.count == 2)
        #expect(items[0].crawledAt == items[1].crawledAt)
        #expect(items[0].crawlTimeMsec == "1785885508354")
    }

    // THREAT-MODEL I23
    @Test("A numeric crawlTimeMsec is still range-checked")
    func numericCrawlTimeIsStillBounded() throws {
        // Leniency is about the JSON type only; the plausibility bound is
        // unchanged, so a number can't do what a string couldn't.
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001","published":1,
        "crawlTimeMsec":1755000000000000,"origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items
        #expect(items[0].crawledAt == nil)
    }

    // THREAT-MODEL I24
    @Test("The stored crawl time never falls in the future")
    func storedCrawlTimeIsBoundedAtNow() throws {
        // `published` is the publisher's own claim — stock FreshRSS stores it as
        // `$value > 1 ? $value : time()`, with no upper bound — and with
        // `crawlTimeMsec` absent it becomes the article's `crawledAt`. The newest
        // `crawledAt` among unread articles is the Mark All Read cutoff, and one
        // row is enough to win it for the whole scope: unbounded, it goes to the
        // server as a future `ts` and sweeps the account read on every device.
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001",
        "published":7226582400,"origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let item = try decoder.decode(ItemsDTO.self, from: json).items[0]

        #expect(item.crawledAt == nil)
        #expect(item.publishedAt == Date(timeIntervalSince1970: 7_226_582_400))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(item.storedCrawledAt(now: now) == now)
        #expect(item.storedCrawledAt() <= Date.now)
    }

    @Test("An ordinary published date is used as-is when there is no crawl time")
    func storedCrawlTimeKeepsAPastPublishedDate() throws {
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001",
        "published":1000,"origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let item = try decoder.decode(ItemsDTO.self, from: json).items[0]
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(item.storedCrawledAt(now: now) == Date(timeIntervalSince1970: 1000))
    }

    @Test("The last crawl time before the Int64 nanosecond range still decodes")
    func lastSafeCrawlTimeDecodes() throws {
        // Year 2199. The cap is year 2200; `Int64(seconds * 1e9)` runs out in
        // 2262, so the accepted range stays well inside it.
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001","published":1,
        "crawlTimeMsec":"7226582400000","origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items
        #expect(items[0].crawledAt == Date(timeIntervalSince1970: 7_226_582_400))
    }

    @Test(
        "An implausible published is clamped, not carried into sorting",
        arguments: [
            // Year 9999, and 1e17 seconds. `JSONDecoder` rejects a non-finite
            // JSON number itself, so absurd-but-finite is what actually arrives.
            (published: "253402300800", expected: 7_258_118_400.0),
            (published: "1e17", expected: 7_258_118_400.0),
            (published: "-1", expected: 0.0),
            (published: "-1e17", expected: 0.0),
        ]
    )
    func implausiblePublishedIsClamped(_ published: String, _ expected: Double) throws {
        // `publishedAt` is non-optional, so there is nothing to fall back to.
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001",
        "published":\(published),"origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items
        #expect(items[0].publishedAt == Date(timeIntervalSince1970: expected))
    }

    @Test("FreshRSS puts the body in summary, not content")
    func bodyComesFromSummary() throws {
        // GReader's own spec uses `content`; FreshRSS only ever sends `summary`.
        // Reading one and not the other would silently produce empty articles.
        let items = try decoder.decode(ItemsDTO.self, from: Fixture.data("contents")).items
        #expect(items.allSatisfy { $0.content == nil })
        #expect(items.allSatisfy { !$0.contentHTML.isEmpty })
    }

    @Test("content wins over summary when a server sends both")
    func contentPreferredOverSummary() throws {
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001","published":1,
        "origin":{"streamId":"feed/1"},"content":{"content":"full"},"summary":{"content":"short"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items
        #expect(items[0].contentHTML == "full")
    }

    /// The body is the one field on this DTO whose size a feed publisher picks,
    /// and everything downstream walks it end to end. #42 is what an unbounded
    /// one cost; the cap is defence in depth behind the `collapse` rewrite.
    // THREAT-MODEL I11
    @Test("A body larger than any real article is cut to the cap")
    func oversizedBodyIsCapped() throws {
        let body = String(repeating: "a", count: ItemDTO.maximumContentCharacters + 5_000)
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001","published":1,
        "origin":{"streamId":"feed/1"},"content":{"content":"\(body)"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items

        #expect(items[0].contentHTML.count == ItemDTO.maximumContentCharacters)
    }

    /// The ordinary article must come back byte-identical, cap or no cap — the
    /// bound exists to stop an attack, not to trim anyone's reading.
    @Test("A body under the cap is returned whole")
    func ordinaryBodyIsUntouched() throws {
        let items = try decoder.decode(ItemsDTO.self, from: Fixture.data("contents")).items
        let longest = try #require(items.map(\.contentHTML).max(by: { $0.count < $1.count }))

        #expect(longest.count < ItemDTO.maximumContentCharacters)
        // Multi-byte characters must not be counted as if they were bytes: a cap
        // measured in UTF-8 would cut a body this one keeps.
        let emoji = String(repeating: "🙂", count: 400_000)
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000002","published":1,
        "origin":{"streamId":"feed/1"},"content":{"content":"\(emoji)"}}]}
        """.utf8)
        #expect(try decoder.decode(ItemsDTO.self, from: json).items[0].contentHTML == emoji)
    }

    /// Issue #70. The duplicate is FreshRSS's, added on its way out of the
    /// server, so it has to be gone before the body is stored — and the pass
    /// that removes it reads `class`, which the sanitizer strips. This asserts
    /// the two run in the order that makes both work, on the markup
    /// `rss.pickysysadmin.ca` actually returns for an Ars item.
    @Test("The server's duplicate image is gone before the body is stored")
    func enclosureDuplicateIsPrunedOnTheWayIn() throws {
        let photo = "https://cdn.arstechnica.net/wp-content/uploads/2026/09/Spectrum-1152x648.jpg"
        let crop = "https://cdn.arstechnica.net/wp-content/uploads/2026/09/Spectrum-500x500.jpg"
        let body = "<p>Isar launched.</p><figure class=\\\"enclosure\\\">"
            + "<p><img class=\\\"enclosure-thumbnail\\\" src=\\\"\(crop)\\\" alt=\\\"\\\" /></p>"
            + "<p class=\\\"enclosure-content\\\"><img src=\\\"\(photo)\\\" alt=\\\"\\\" /></p>"
            + "<p class=\\\"enclosure-credits\\\">© Isar Aerospace</p></figure>"
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000003","published":1,
        "origin":{"streamId":"feed/2"},"summary":{"content":"\(body)"}}]}
        """.utf8)

        let html = try decoder.decode(ItemsDTO.self, from: json).items[0].contentHTML
        #expect(html.contains(photo))
        #expect(!html.contains(crop), "the square crop is the server's second copy of the photo")
        #expect(!html.contains("class="), "the sanitizer still runs, and still has no class")
    }

    @Test("Read state is carried in the categories array")
    func readStateComesFromCategories() throws {
        let items = try decoder.decode(ItemsDTO.self, from: Fixture.data("contents")).items
        #expect(items[0].isRead == false)
        #expect(items[1].isRead == true)
        #expect(items.allSatisfy { !$0.isStarred })
    }

    @Test("Feed-level tags are ignored when reading category membership")
    func categoryNamesIgnoreFeedTags() throws {
        // Krebs items carry the feed's own topic tags alongside the FreshRSS
        // category; only the `user/-/label/` ones are ours.
        let items = try decoder.decode(ItemsDTO.self, from: Fixture.data("contents")).items
        let krebs = try #require(items.first { $0.feedID == "feed/3" })
        #expect(krebs.categoryNames == ["Category 1"])
    }

    @Test("An item with no body decodes to an empty string, not a failure")
    func emptyBodyDecodes() throws {
        let json = Data("""
        {"items":[{"id":"tag:google.com,2005:reader/item/0000000000000001","published":0,
        "origin":{"streamId":"feed/1"}}]}
        """.utf8)
        let items = try decoder.decode(ItemsDTO.self, from: json).items

        #expect(items[0].contentHTML.isEmpty)
        #expect(items[0].url == nil)
        #expect(items[0].title == nil)
        #expect(items[0].categories.isEmpty)
    }

    @Test("Malformed JSON fails rather than decoding to something empty")
    func malformedPayloadThrows() {
        #expect(throws: (any Error).self) {
            try decoder.decode(ItemsDTO.self, from: Data("not json".utf8))
        }
        #expect(throws: (any Error).self) {
            try decoder.decode(SubscriptionListDTO.self, from: Data("{}".utf8))
        }
    }

    // MARK: user-info

    @Test("User info decodes with an empty email")
    func userInfoDecodes() throws {
        let info = try decoder.decode(UserInfoDTO.self, from: Fixture.data("user-info"))
        #expect(info.userId == "claude")
        #expect(info.userName == "claude")
        #expect(info.userEmail == "")
    }
}
