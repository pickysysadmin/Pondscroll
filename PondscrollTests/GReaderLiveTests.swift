//
//  GReaderLiveTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Read-only checks against a real FreshRSS server.
///
/// Credentials come from the environment and never from a file, so a fresh
/// clone stays green and nothing secret can be committed. Set:
///
/// ```
/// PONDSCROLL_TEST_URL       https://rss.example.com
/// PONDSCROLL_TEST_USER      username
/// PONDSCROLL_TEST_PASSWORD  API password (not the web login)
/// ```
///
/// Point these at the dev instance only — see `docs/DEV_INSTANCE.md`. Nothing
/// here mutates read state, but Chunk 3's sync tests will.
@Suite("GReader live integration", .enabled(if: LiveCredentials.current != nil))
struct GReaderLiveTests {

    private func makeClient() throws -> GReaderClient {
        let credentials = try #require(LiveCredentials.current)
        return try GReaderClient(credentials: credentials)
    }

    @Test("Logs in and identifies the account")
    func authenticates() async throws {
        let client = try makeClient()
        try await client.authenticate()

        let info = try await client.userInfo()
        #expect(!info.userId.isEmpty)
    }

    @Test("Reads subscriptions, categories and counts")
    func readsAccountShape() async throws {
        let client = try makeClient()

        let subscriptions = try await client.subscriptions()
        #expect(!subscriptions.isEmpty)
        #expect(subscriptions.allSatisfy { $0.id.hasPrefix("feed/") })

        let categories = try await client.tags().filter(\.isCategory)
        #expect(!categories.isEmpty)

        let counts = try await client.unreadCounts()
        #expect(counts.readingListTotal != nil)
    }

    @Test("Pages unread ids and fetches their bodies")
    func readsUnreadItems() async throws {
        let client = try makeClient()

        // A small page size on purpose — this is the only way to exercise
        // continuation handling against a server rather than a fixture.
        let ids = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        try #require(!ids.isEmpty, "The test account has no unread items to page through.")
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { $0.hasPrefix(ItemIdentifier.longPrefix) })

        let items = try await client.contents(ids: Array(ids.prefix(3)))
        #expect(items.count == min(3, ids.count))
        #expect(items.allSatisfy { !$0.feedID.isEmpty })
        #expect(items.contains { !$0.contentHTML.isEmpty })
    }

    @Test("Reads a category whose name needs escaping")
    func readsPunctuatedCategory() async throws {
        let client = try makeClient()

        let categories = try await client.tags().filter(\.isCategory)
        let punctuated = categories.first { name in
            guard let label = name.name else { return false }
            return label.contains(where: { !$0.isLetter && !$0.isNumber && $0 != " " })
        }
        try #require(punctuated != nil, "No punctuated category on this account to exercise.")

        // Asserting only that the server accepted the escaping — an empty
        // category is a legitimate result.
        _ = try await client.allItemIDs(in: punctuated!.stream, excluding: .read, pageSize: 5)
    }
}

/// Live credentials from the environment, or `nil` when the suite should skip.
nonisolated enum LiveCredentials {
    static var current: GReaderCredentials? {
        let environment = ProcessInfo.processInfo.environment
        // The scheme forwards these as build-setting references, so an unset
        // variable arrives as an empty string rather than as absent.
        guard let urlString = environment["PONDSCROLL_TEST_URL"], !urlString.isEmpty,
              let url = URL(string: urlString),
              let username = environment["PONDSCROLL_TEST_USER"], !username.isEmpty,
              let password = environment["PONDSCROLL_TEST_PASSWORD"], !password.isEmpty else {
            return nil
        }
        return GReaderCredentials(serverURL: url, username: username, password: password)
    }
}
