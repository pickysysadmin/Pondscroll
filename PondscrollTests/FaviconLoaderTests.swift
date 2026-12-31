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

    /// The configured sync server. `FaviconLoader` fetches from this host and
    /// no other, so every test has to say which host it is pretending to be.
    private static let host = "rss.pickysysadmin.ca"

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
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds(), from: Self.host)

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

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == nil)
        #expect(FeedIcon.resolve(feed.iconData) == .fallback)
    }

    // THREAT-MODEL I27
    @Test("An http icon URL is never requested")
    func rejectsInsecureIconURL() async throws {
        // Same transport rule as the API. No ATS exception exists, so the
        // request would fail anyway — refusing it up front keeps the reason
        // legible.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "http://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    // THREAT-MODEL I27
    @Test("A 200 that isn't an image is not cached")
    func rejectsNonImageBody() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            // Explicitly on the configured host, so this test fails for the
            // reason it is about rather than being short-circuited by the
            // host rule — the shared fixture defaults to example.com.
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok("<!DOCTYPE html><html>not found</html>") }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(!wrote)
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == nil)
    }

    // THREAT-MODEL I27
    @Test("An oversized body is not cached")
    func rejectsOversizedBody() async throws {
        // No `Content-Length`, so the declared-length check below cannot be
        // what rejects this one: the cap has to be enforced against the bytes
        // as they arrive.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            // Explicitly on the configured host, so this test fails for the
            // reason it is about rather than being short-circuited by the
            // host rule — the shared fixture defaults to example.com.
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        let huge = Self.png + Data(repeating: 0, count: FaviconLoader.maxBytes)
        StubURLProtocol.install { _ in .ok(huge) }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(!wrote)
    }

    @Test("A body that declares itself oversized is refused before it is read")
    func rejectsOversizedContentLength() async throws {
        // The body here is a perfectly good PNG and would be cached on its own
        // merits; the only thing wrong with this exchange is the length it
        // announces. Caching it would mean the header was never consulted.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            // Explicitly on the configured host, so this test fails for the
            // reason it is about rather than being short-circuited by the
            // host rule — the shared fixture defaults to example.com.
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in
            StubExchange(
                status: 200,
                body: Self.png,
                headers: ["Content-Length": "\(FaviconLoader.maxBytes + 1)"]
            )
        }

        let wrote = await makeLoader(store).fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(!wrote)
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == nil)
    }

    @Test("A failed download isn't retried on the next pass")
    func failureIsNotRetried() async throws {
        // "No bytes" is also the state of an icon nobody has tried yet, so
        // without the in-actor failure list a 404 would be re-requested on every
        // single refresh, forever.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            // Explicitly on the configured host, so this test fails for the
            // reason it is about rather than being short-circuited by the
            // host rule — the shared fixture defaults to example.com.
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .status(404) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)
        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test("An explicit refresh clears the failure list")
    func retryFailuresAllowsAnotherAttempt() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            // Explicitly on the configured host, so this test fails for the
            // reason it is about rather than being short-circuited by the
            // host rule — the shared fixture defaults to example.com.
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .status(500) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)
        await loader.retryFailures()
        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(StubURLProtocol.requests.count == 2)
    }

    @Test("An icon already cached is not downloaded again")
    func cachedIconIsNotRefetched() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            // Explicitly on the configured host, so this test fails for the
            // reason it is about rather than being short-circuited by the
            // host rule — the shared fixture defaults to example.com.
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)
        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)

        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test("Moving the icon URL drops the cached bytes and refetches")
    func movedIconURLIsRefetched() async throws {
        // `Feed.apply` clears `iconData` when the URL changes, which is what
        // makes "fetch only what has no bytes" correct rather than sticky.
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/old.png")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let loader = makeLoader(store)
        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)

        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/new.png")
        ])
        let cleared = try await store.feeds().first?.iconData
        #expect(cleared == nil)

        await loader.fetchMissing(for: try await store.feeds(), from: Self.host)

        let refetched = try await store.feeds().first?.iconData
        #expect(StubURLProtocol.requests.count == 2)
        #expect(refetched == Self.png)
    }

    // MARK: - Host rule

    /// The rule that closes the SSRF: `iconUrl` is a field the server fills in,
    /// and a server that relays the publisher's declared favicon URL rather than
    /// proxying it would otherwise hand this loader an arbitrary host to fetch,
    /// automatically, on sync.
    @Test("An icon URL on any other host is never requested")
    func foreignHostIsRefused() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://attacker.example/i.png")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(
            for: try await store.feeds(),
            from: Self.host
        )

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == nil)
    }

    /// A subdomain is a different host. Matching by suffix would make
    /// `evil.rss.pickysysadmin.ca` pass, and the point of the rule is that only the host
    /// the user configured is trusted.
    @Test("A subdomain of the server is still a different host")
    func subdomainIsRefused() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://evil.rss.pickysysadmin.ca/i.png")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(
            for: try await store.feeds(),
            from: Self.host
        )

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    /// The port is part of the origin. Comparing names alone let a redirect to
    /// `https://rss.pickysysadmin.ca:8443/` through on a server configured for 443, which
    /// is a way to reach any TCP port on that machine.
    // THREAT-MODEL I27
    @Test("A different port on the server's own host is refused")
    func otherPortOnServerHostIsRefused() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca:8443/i.png")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(
            for: try await store.feeds(),
            from: Self.host
        )

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    /// The reverse, and the reason the rule can't just refuse every explicit
    /// port: a server the user configured on `:8443` serves its own icons from
    /// `:8443`, and must keep working.
    @Test("A server configured on a non-standard port fetches its own icons")
    func configuredPortIsHonoured() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca:8443/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(
            for: try await store.feeds(),
            from: "rss.pickysysadmin.ca:8443"
        )

        #expect(wrote)
    }

    @Test("An explicit :443 is the same origin as no port at all")
    func explicitDefaultPortMatches() {
        #expect(FaviconLoader.matches(
            authority: "rss.pickysysadmin.ca",
            url: URL(string: "https://rss.pickysysadmin.ca:443/f.php")!
        ))
        #expect(FaviconLoader.matches(
            authority: "rss.pickysysadmin.ca:443",
            url: URL(string: "https://rss.pickysysadmin.ca/f.php")!
        ))
    }

    @Test("The authority for a server URL carries its port, bracketing IPv6")
    func authorityBuildsFromServerURL() {
        #expect(FaviconLoader.authority(of: URL(string: "https://rss.pickysysadmin.ca/api/")!)
                == "rss.pickysysadmin.ca")
        #expect(FaviconLoader.authority(of: URL(string: "https://rss.pickysysadmin.ca:8443/api/")!)
                == "rss.pickysysadmin.ca:8443")
        // Bracketed, because `::1` with a port and `::1` without one are
        // otherwise the same string of colons.
        #expect(FaviconLoader.authority(of: URL(string: "https://[fd00::1]/api/")!)
                == "[fd00::1]")
        #expect(FaviconLoader.authority(of: URL(string: "https://[fd00::1]:8443/api/")!)
                == "[fd00::1]:8443")
    }

    @Test("An IPv6 server keeps its whole address rather than losing a group to a port")
    func ipv6AuthorityMatches() {
        let server = URL(string: "https://[fd00::1]/api/")!
        let authority = FaviconLoader.authority(of: server)!
        #expect(FaviconLoader.matches(
            authority: authority,
            url: URL(string: "https://[fd00::1]/f.php")!
        ))
        // Reading `fd00::1` as host `fd00:` on port 1 would have matched this.
        #expect(!FaviconLoader.matches(
            authority: authority,
            url: URL(string: "https://[fd00::1]:1/f.php")!
        ))
        #expect(FaviconLoader.matches(
            authority: FaviconLoader.authority(of: URL(string: "https://[fd00::1]:8443/")!)!,
            url: URL(string: "https://[fd00::1]:8443/f.php")!
        ))
    }

    /// Case and a rooted trailing dot are the same name, not a different one.
    /// Refusing these would break ordinary URLs rather than hostile ones.
    @Test("Host matching ignores case and a trailing dot")
    func hostMatchingIsForgiving() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://RSS.PickySysAdmin.CA./f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(
            for: try await store.feeds(),
            from: Self.host
        )

        #expect(wrote)
    }

    /// The initial check vets one URL. Without the same rule on every hop, the
    /// server could answer `302 Location: http://192.168.1.1/` and the fetch
    /// would follow it straight off the host.
    // THREAT-MODEL I27
    @Test("A redirect off the server's host is not followed")
    func offHostRedirectIsRefused() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { request in
            request.url.absoluteString.contains("f.php")
                ? .redirect(to: URL(string: "http://192.168.1.1/setup.cgi")!)
                : .ok(Self.png)
        }

        let wrote = await makeLoader(store).fetchMissing(
            for: try await store.feeds(),
            from: Self.host
        )

        #expect(!wrote)
        // The redirect was offered and refused: the second hop never happened.
        #expect(!StubURLProtocol.requests.contains { $0.url.host() == "192.168.1.1" })
        let feed = try #require(try await store.feeds().first)
        #expect(feed.iconData == nil)
    }

    /// No account, no host to trust, nothing to fetch.
    @Test("With no configured host nothing is requested")
    func noHostFetchesNothing() async throws {
        defer { StubURLProtocol.reset() }
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.pickysysadmin.ca/f.php?h=abc")
        ])
        StubURLProtocol.install { _ in .ok(Self.png) }

        let wrote = await makeLoader(store).fetchMissing(
            for: try await store.feeds(),
            from: nil
        )

        #expect(!wrote)
        #expect(StubURLProtocol.requests.isEmpty)
    }
}
