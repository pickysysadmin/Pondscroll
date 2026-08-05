//
//  FaviconLoaderTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// `.serialized` because `StubURLProtocol`'s handler and request log are static.
@Suite("Favicon loader", .serialized)
nonisolated struct FaviconLoaderTests {

    private static let png = FeedIconTests.onePixelPNG

    private func makeLoader(
        _ store: SwiftDataStore
    ) -> FaviconLoader {
        FaviconLoader(feeds: store, session: StubURLProtocol.makeSession())
    }

    @Test("A downloaded icon is cached on the feed")
    func cachesDownloadedIcon() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.fizi.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds())

        #expect(wrote)
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == Self.png)
    }

    @Test("A feed with no icon URL is left alone")
    func feedWithoutIconURLIsSkipped() async throws {
        // The dev instance has no favicon-less feed — all three have icons — so
        // this is the only coverage the fallback path gets.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2", iconURL: nil)])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds())

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == nil)
        #expect(FeedIcon.resolve(feed.iconData) == .fallback)
    }

    @Test("An http icon URL is never requested")
    func rejectsInsecureIconURL() async throws {
        // Same transport rule as the API. No ATS exception exists, so the
        // request would fail anyway — refusing it up front keeps the reason
        // legible.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "http://example.com/favicon.ico")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds())

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    @Test("A 200 that isn't an image is not cached")
    func rejectsNonImageBody() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2")])
        StubURLProtocol.install { _ in .ok("<!DOCTYPE html><html>not found</html>") }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds())

        #expect(!wrote)
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == nil)
    }

    @Test("An oversized body is not cached")
    func rejectsOversizedBody() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2")])
        let huge = Self.png + Data(repeating: 0, count: FaviconLoader.maxBytes)
        StubURLProtocol.install { _ in .ok(huge) }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds())

        #expect(!wrote)
    }

    @Test("A failed download isn't retried on the next pass")
    func failureIsNotRetried() async throws {
        // "No bytes" is also the state of an icon nobody has tried yet, so
        // without the in-actor failure list a 404 would be re-requested on every
        // single refresh, forever.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2")])
        StubURLProtocol.install { _ in .status(404) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds())
        await loader.fetchMissing(for: try await store.feeds())

        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test("An explicit refresh clears the failure list")
    func retryFailuresAllowsAnotherAttempt() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2")])
        StubURLProtocol.install { _ in .status(500) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds())
        await loader.retryFailures()
        await loader.fetchMissing(for: try await store.feeds())

        #expect(StubURLProtocol.requests.count == 2)
    }

    @Test("An icon already cached is not downloaded again")
    func cachedIconIsNotRefetched() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [Sample.subscription(id: "feed/2")])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds())
        await loader.fetchMissing(for: try await store.feeds())

        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test("Moving the icon URL drops the cached bytes and refetches")
    func movedIconURLIsRefetched() async throws {
        // `Feed.apply` clears `iconData` when the URL changes, which is what
        // makes "fetch only what has no bytes" correct rather than sticky.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://example.com/old.png")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds())

        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://example.com/new.png")
        ])
        let cleared = try await store.feeds().first?.iconData
        #expect(cleared == nil)

        await loader.fetchMissing(for: try await store.feeds())

        let refetched = try await store.feeds().first?.iconData
        #expect(StubURLProtocol.requests.count == 2)
        #expect(refetched == Self.png)
    }
}
