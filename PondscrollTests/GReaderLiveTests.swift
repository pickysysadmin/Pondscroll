//
//  GReaderLiveTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Read-only checks against a real FreshRSS server.
///
/// Credentials come from `.env.local` at the repo root, or from the process
/// environment if it happens to carry them. Both are untracked, so a fresh
/// clone skips this suite rather than failing it.
///
/// ```
/// PONDSCROLL_TEST_URL=https://rss.example.com
/// PONDSCROLL_TEST_USER=username
/// PONDSCROLL_TEST_PASSWORD=API password, not the web login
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
        let pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 5)
        let ids = pull.ids
        try #require(!ids.isEmpty, "The test account has no unread items to page through.")
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { $0.hasPrefix(ItemIdentifier.longPrefix) })
        #expect(!pull.isTruncated, "The dev account is nowhere near the 25 000 ceiling.")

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

/// Live credentials for the suite, or `nil` when it should skip.
///
/// The file is the primary source rather than the process environment because
/// unit tests run inside the app host, and the app host does **not** inherit the
/// shell's environment — `PONDSCROLL_TEST_URL=… xcodebuild test` looks like it
/// works and silently skips everything. Scheme variables do arrive, but Xcode
/// rewrites the shared scheme on its own schedule and drops them.
nonisolated enum LiveCredentials {

    /// Untracked, and matched by the `.env.*` rule in `.gitignore`.
    static let fileName = ".env.local"

    static var current: GReaderCredentials? {
        let values = fileValues.merging(ProcessInfo.processInfo.environment) { _, environment in
            environment
        }

        guard let urlString = values["PONDSCROLL_TEST_URL"], !urlString.isEmpty,
              let url = URL(string: urlString),
              let username = values["PONDSCROLL_TEST_USER"], !username.isEmpty,
              let password = values["PONDSCROLL_TEST_PASSWORD"], !password.isEmpty else {
            return nil
        }
        return GReaderCredentials(serverURL: url, username: username, password: password)
    }

    /// The repo root, derived from this file's compile-time path.
    ///
    /// The test bundle has no idea where the checkout lives, and `#filePath`
    /// is the only thing that does. Test-only: it bakes an absolute path from
    /// the build machine into the binary, which is fine here and would not be
    /// in the app.
    static var repositoryRoot: URL {
        URL(filePath: #filePath)          // …/PondscrollTests/GReaderLiveTests.swift
            .deletingLastPathComponent()  // …/PondscrollTests
            .deletingLastPathComponent()  // repo root
    }

    /// `KEY=value` lines from `.env.local`, if it exists. Blank lines and `#`
    /// comments are ignored; surrounding quotes are stripped.
    private static var fileValues: [String: String] {
        let url = repositoryRoot.appending(path: fileName)
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [:] }

        var values: [String: String] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }

            let halves = trimmed.split(separator: "=", maxSplits: 1)
            guard halves.count == 2 else { continue }

            let key = halves[0].trimmingCharacters(in: .whitespaces)
            var value = halves[1].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }
}
