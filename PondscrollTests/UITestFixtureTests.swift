//
//  UITestFixtureTests.swift
//  PondscrollTests
//

import Foundation
import Testing
@testable import Pondscroll

/// Pins the shape of the corpus `PondscrollUITests` asserts against.
///
/// The UI test target can't import the app, so `UITest.Fixture` restates the
/// numbers and this suite is what stops the two drifting. It also catches the
/// failure mode that is otherwise invisible: a malformed payload makes
/// `UITestFixture.seed` log and return, and every UI test then fails on missing
/// rows with no clue why.
@Suite("UI test fixture")
struct UITestFixtureTests {

    @Test("Seeds the categories, feeds and articles it claims to")
    func seedsWhatItClaims() async throws {
        let store = try makeTestStore()
        await UITestFixture.seed(into: store)

        let categories = try await store.categories()
        #expect(categories.count == 3)
        #expect(categories.contains { $0.name == "News & Analysis" })
        #expect(categories.contains { $0.name == "Security, Daily" })
        // The user tag in the payload is not a folder, so it must not have
        // become a category — the Chunk 2 finding, kept live.
        #expect(!categories.contains { $0.name == "Saved for later" })

        let feeds = try await store.feeds()
        #expect(feeds.count == 5)
        // No icon URLs anywhere, so a UI-test run cannot reach the network for
        // a favicon and Pane 1's fallback icon is on screen for every row.
        #expect(feeds.allSatisfy { $0.iconURL == nil })

        let articles = try await store.articles(matching: ArticleQuery(scope: .all, readFilter: .all))
        #expect(articles.count == UITestFixture.articleCount)
        #expect(articles.count == 120)

        let unread = try await store.unreadIDs()
        #expect(unread.count == UITestFixture.unreadArticleCount)
        #expect(unread.count == 108)
    }

    @Test("Every article carries a body, a link and a feed that exists")
    func articlesAreComplete() async throws {
        let store = try makeTestStore()
        await UITestFixture.seed(into: store)

        let feedIDs = Set(try await store.feeds().map(\.id))
        let articles = try await store.articles(matching: ArticleQuery(scope: .all, readFilter: .all))

        #expect(articles.allSatisfy { !$0.contentHTML.isEmpty })
        #expect(articles.allSatisfy { $0.url != nil })
        #expect(articles.allSatisfy { feedIDs.contains($0.feedID) })
        // Ids are long form everywhere in the app, and the UI tests address
        // rows by them.
        #expect(articles.allSatisfy { $0.id.hasPrefix(ItemIdentifier.longPrefix) })
    }

    @Test("Dates are in the past and span today, yesterday and older")
    func datesSpanTheGroupHeaders() async throws {
        let store = try makeTestStore()
        await UITestFixture.seed(into: store)

        let articles = try await store.articles(matching: ArticleQuery(scope: .all, readFilter: .all))
        let now = Date.now
        // An article dated in the future would sort and group differently
        // depending on the hour the suite ran.
        #expect(articles.allSatisfy { $0.publishedAt <= now })

        let calendar = Calendar.current
        let days = Set(articles.map { calendar.startOfDay(for: $0.publishedAt) })
        #expect(days.contains(calendar.startOfDay(for: now)))
        #expect(days.contains(calendar.startOfDay(for: now.addingTimeInterval(-86_400))))
        #expect(days.count >= 3)
    }

    @Test("The list order the UI tests rely on holds")
    func newestArticleIsTheFirstIndex() async throws {
        let store = try makeTestStore()
        await UITestFixture.seed(into: store)

        let articles = try await store.articles(matching: ArticleQuery(scope: .all, readFilter: .all))
        let newest = try #require(articles.max { $0.publishedAt < $1.publishedAt })
        #expect(newest.id == UITestFixture.articleID(at: 0))

        // Feeds are assigned round-robin, so the newest article overall and the
        // newest in `feed/2` are different articles. `testSelectingAFeedRescopes
        // TheList` is exactly that difference.
        let feedTwo = try await store.articles(
            matching: ArticleQuery(scope: .feed("feed/2"), readFilter: .all)
        )
        let newestInFeedTwo = try #require(feedTwo.max { $0.publishedAt < $1.publishedAt })
        #expect(newestInFeedTwo.id != newest.id)
        #expect(newestInFeedTwo.id == UITestFixture.articleID(at: 1))
    }
}
