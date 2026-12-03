//
//  UITestFixture.swift
//  Pondscroll
//

import Foundation

/// A deterministic cache for XCUITest, seeded on launch behind a second launch
/// argument.
///
/// **Why this exists at all.** Every committed UI test through Chunk 9 launched
/// with `-PondscrollUITesting` alone: an in-memory container, no account, no
/// network — and therefore nothing to open. That is safe in a parallelized
/// target and useless for the three things Chunk 10 is asked to pin
/// permanently: three-pane navigation, sticky read, and the iPad
/// background/foreground/rotate case. Each of those needs articles on screen.
///
/// The alternative was pointing `PondscrollUITests` at the dev account the way
/// `PondscrollTests` already does. That was rejected: a permanent suite that
/// signs into a shared FreshRSS user marks articles read on every run, has to
/// un-mark them afterwards to stay repeatable, needs the target made serial
/// (the Chunk 3 race), and fails offline. Live runs against `rss.pickysysadmin.ca` stay
/// what they have been since Chunk 4 — temporary walkthroughs, deleted after.
///
/// So the corpus is generated here, decoded through the *same* DTO path a real
/// sync uses (`JSONDecoder` → `TagListDTO` / `SubscriptionListDTO` / `ItemsDTO`
/// → `replaceCategories` / `replaceFeeds` / `upsert`), which means the fixture
/// can't drift away from the mapping the app actually runs. Nothing here
/// bypasses the repository seam.
///
/// **Not `#if DEBUG`.** The guard is the launch argument, which no shipped
/// build passes; a `DEBUG`-only seeder would instead make a Release UI-test run
/// launch into an empty cache and fail for a reason that looks like an app bug.
///
/// Dates are relative to launch, so `TODAY` and `YESTERDAY` group headers are
/// real ones. Everything is in the past — an article dated an hour from now
/// would sort and group differently depending on the time of day the suite ran.
enum UITestFixture {

    /// Passed alongside `AppEnvironment.uiTestingArgument`, never instead of it:
    /// the in-memory container and the suppressed launch sync both come from
    /// that one, and this seeds what it left empty.
    static let argument = "-PondscrollUITestFixture"

    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains(argument)
    }

    /// Passed with `argument`: every paragraph runs to several sentences, not
    /// one (#121). An iPad's reader column is wide enough that the usual body
    /// is barely more than a screen even at the largest text size, so it
    /// reaches the end before it leaves the first paragraph. Opt-in, because
    /// every other test that opens an article measures the usual body.
    static let longParagraphsArgument = "-PondscrollUITestLongParagraphs"

    /// Sentences per paragraph under `longParagraphsArgument`.
    static let longParagraphSentences = 8

    private static var sentencesPerParagraph: Int {
        ProcessInfo.processInfo.arguments.contains(longParagraphsArgument) ? longParagraphSentences : 1
    }

    // MARK: - Shape

    /// 10 days × 12 articles. Enough that the list scrolls on every device, that
    /// `TODAY` and `YESTERDAY` are both populated, and that a scroll is worth
    /// timing.
    static let daysCovered = 10
    static let articlesPerDay = 12
    static var articleCount: Int { daysCovered * articlesPerDay }

    /// The oldest dozen are read, so the unread and all filters show different
    /// lists and mark-all-as-read has something to do.
    static let readArticleCount = 12
    static var unreadArticleCount: Int { articleCount - readArticleCount }

    /// Category names carry a space, a comma and an ampersand for the same
    /// reason the dev account's do — those are the strings that break encoding
    /// and identifier matching. `Empty Shelf` has no feeds, covering Pane 1's
    /// empty-category rendering.
    private static let categoryNames = ["News & Analysis", "Security, Daily", "Empty Shelf"]

    private struct FixtureFeed {
        let id: String
        let title: String
        let site: String
        /// Nil files the feed at the sidebar's top level, beside the categories.
        let category: String?
    }

    private static let feeds: [FixtureFeed] = [
        FixtureFeed(id: "feed/1", title: "Ars Technica", site: "arstechnica.example", category: "News & Analysis"),
        FixtureFeed(id: "feed/2", title: "The Verge", site: "verge.example", category: "News & Analysis"),
        FixtureFeed(id: "feed/3", title: "Krebs on Security", site: "krebs.example", category: "Security, Daily"),
        FixtureFeed(id: "feed/4", title: "Bleeping Computer", site: "bleeping.example", category: "Security, Daily"),
        FixtureFeed(id: "feed/5", title: "Pondside Weekly", site: "pondside.example", category: nil)
    ]

    /// The article ids the fixture mints, in list order — newest first, which is
    /// the order Pane 2 shows them in.
    ///
    /// Long form, because that is what the app stores everywhere. A test that
    /// needs a specific row can compute the identifier from the index rather
    /// than transcribing a hex string.
    static func articleID(at index: Int) -> String {
        ItemIdentifier.long(fromDecimal: String(1_700_000_000_000 + index)) ?? ""
    }

    // MARK: - Seeding

    /// Replaces whatever is in the store with the fixture.
    ///
    /// Safe to call more than once — `replaceCategories` and `replaceFeeds` are
    /// replacements by contract and `upsert` is idempotent by test — but the
    /// caller only does it at launch.
    static func seed(into store: SwiftDataStore) async {
        let decoder = JSONDecoder()
        do {
            let tags = try decoder.decode(TagListDTO.self, from: Data(tagListJSON.utf8))
            try await store.replaceCategories(from: tags.tags)

            let subscriptions = try decoder.decode(
                SubscriptionListDTO.self,
                from: Data(subscriptionListJSON.utf8)
            )
            try await store.replaceFeeds(from: subscriptions.subscriptions)

            let items = try decoder.decode(ItemsDTO.self, from: Data(itemsJSON(now: .now).utf8))
            try await store.upsert(items.items)
        } catch {
            // A UI test whose fixture failed to seed should fail on the missing
            // rows, with this line in the log saying why.
            print("[Pondscroll] UI test fixture failed to seed: \(error)")
        }
    }

    // MARK: - Payloads

    private static var tagListJSON: String {
        let tags = categoryNames
            .map { #"{"id":"user/-/label/\#($0)","type":"folder"}"# }
            .joined(separator: ",")
        // One user tag among the folders, which `TagDTO.isFolder` must not turn
        // into a category — the Chunk 2 finding, kept live in the UI.
        return #"{"tags":[\#(tags),{"id":"user/-/label/Saved for later","type":"tag"}]}"#
    }

    private static var subscriptionListJSON: String {
        let entries = feeds.map { feed -> String in
            let categories = feed.category.map {
                #"[{"id":"user/-/label/\#($0)","label":"\#($0)"}]"#
            } ?? "[]"
            // No `iconUrl` on purpose. `FaviconLoader` only fetches a feed that
            // has one, so the fixture cannot reach the network — and Pane 1's
            // icon fallback is on screen for every row, which is the one path
            // live data has never covered.
            return """
            {"id":"\(feed.id)","title":"\(feed.title)",\
            "url":"https://\(feed.site)/feed.xml",\
            "htmlUrl":"https://\(feed.site)/",\
            "categories":\(categories)}
            """
        }
        return #"{"subscriptions":[\#(entries.joined(separator: ","))]}"#
    }

    /// `now` is a parameter so the payload is a pure function of it — the same
    /// property the tests lean on when they assert a `TODAY` header exists.
    private static func itemsJSON(now: Date) -> String {
        let items = (0..<articleCount).map { index -> String in
            let feed = feeds[index % feeds.count]
            let day = index / articlesPerDay
            // Strictly in the past, and stepped inside the day so rows within a
            // group have distinct times.
            let published = now
                .addingTimeInterval(-Double(day) * 86_400)
                .addingTimeInterval(-Double(index % articlesPerDay) * 600)
            let crawled = published.addingTimeInterval(60)
            let isRead = index >= articleCount - readArticleCount
            let streams = isRead
                ? #""user/-/state/com.google/reading-list","user/-/state/com.google/read""#
                : #""user/-/state/com.google/reading-list""#

            return """
            {"id":"\(articleID(at: index))",\
            "title":"\(title(at: index, feed: feed))",\
            "author":"\(author(at: index))",\
            "published":\(Int(published.timeIntervalSince1970)),\
            "crawlTimeMsec":"\(Int(crawled.timeIntervalSince1970 * 1000))",\
            "origin":{"streamId":"\(feed.id)","title":"\(feed.title)"},\
            "categories":[\(streams)],\
            "alternate":[{"href":"https://\(feed.site)/article-\(index)"}],\
            "summary":{"content":"\(body(at: index, feed: feed))"}}
            """
        }
        return #"{"items":[\#(items.joined(separator: ","))]}"#
    }

    // MARK: - Text

    // Every string below is JSON-safe as written: no quotes, no backslashes, no
    // newlines. That is what lets the payloads be interpolated rather than
    // encoded, and it is worth keeping true.

    private static func title(at index: Int, feed: FixtureFeed) -> String {
        "\(headlines[index % headlines.count]) (item \(index))"
    }

    private static let headlines = [
        "A quiet week for the pond",
        "Reeds, rushes and the long view",
        "What the heron saw at first light",
        "Notes from the shallow end",
        "The gravel bar moves again",
        "Counting mayflies before the rain",
        "An argument about water levels",
        "Silt, and what it remembers",
        "The willow that leans too far",
        "Three ways to read a current",
        "Frogspawn arrives ahead of schedule",
        "On the etiquette of skipping stones"
    ]

    private static func author(at index: Int) -> String {
        // Every third item has no author, which is the case the reader's byline
        // falls back to the source name for.
        index % 3 == 0 ? "" : bylines[index % bylines.count]
    }

    private static let bylines = ["A. Wren", "B. Otter", "C. Kingfisher", "D. Newt"]

    /// Long enough that the rendered body has a measurable height and the reader
    /// actually scrolls, short enough that 120 of them seed instantly.
    private static func body(at index: Int, feed: FixtureFeed) -> String {
        let sentences = sentencesPerParagraph
        let paragraphs = (0..<6).map { paragraph in
            let text = (0..<sentences)
                .map { filler[(index + paragraph + $0) % filler.count] }
                .joined(separator: " ")
            return "<p>Fixture paragraph \(paragraph + 1) of article \(index), from "
                + "\(feed.title). \(text)</p>"
        }
        // One article carries an image with hover text, the way xkcd's do, so
        // the reader's folded note under it can be tapped open (#119). The
        // second row rather than the first, so the tests that open the first
        // article measure the same body they always have. No `src`, and an
        // empty `alt`: it draws nothing and fetches nothing.
        let note = index == imageNoteArticleIndex ? "<img alt='' title='\(imageNoteText)'>" : ""
        return "<h2>\(feed.title)</h2>" + note + paragraphs.joined()
    }

    static let imageNoteArticleIndex = 1
    static let imageNoteText = "A heron, reading over your shoulder."

    private static let filler = [
        "The water is high enough this morning that the stepping stones are under it, "
        + "and nobody has thought to say so at the gate.",
        "Everything downstream of the weir has been rearranged overnight, which the "
        + "map does not reflect and will not for some time.",
        "Two observations disagree about the same afternoon, and the disagreement is "
        + "the more interesting of the two records.",
        "A count taken from the bank and a count taken from the bridge differ by "
        + "roughly a third, every time, in the same direction.",
        "The reeds on the far side came in late and then all at once, which is the "
        + "pattern the previous three years also took.",
        "None of this would matter except that the same question gets asked again "
        + "every spring as though it were new."
    ]
}
