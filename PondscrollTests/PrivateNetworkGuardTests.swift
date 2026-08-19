//
//  PrivateNetworkGuardTests.swift
//  PondscrollTests
//

import Foundation
import Testing
@testable import Pondscroll

/// The gate between a feed's article link and the user's own network.
///
/// The link is arbitrary text supplied by whoever publishes the feed, and until
/// this existed the only rule applied to it was `https`, on the *first* URL
/// only — so `https://evil.example/post` answering `302 Location:
/// http://192.168.1.1/…` was followed. Every test here is a refusal, because
/// that is the whole job.
///
/// **No test resolves a name.** Numeric hosts are used throughout, which
/// `getaddrinfo` answers from the string itself, so nothing here touches DNS or
/// the network.
@Suite("Private network guard")
struct PrivateNetworkGuardTests {

    private func url(_ string: String) throws -> URL {
        try #require(URL(string: string))
    }

    // MARK: - Addresses

    @Test(
        "Loopback is refused in every spelling it has",
        arguments: [
            "127.0.0.1",        // the obvious one
            "127.0.0.53",       // the rest of 127/8, not just .1
            "[::1]",            // IPv6 loopback, bracketed as a URL carries it
            "::1",              // and unbracketed, as `URL.host()` may hand it over
            "127.1",            // inet_aton shorthand — getaddrinfo accepts it
            "2130706433",       // the same address as a bare integer
            "0x7f.0.0.1",       // and in hex
            "[::ffff:127.0.0.1]",  // IPv4-mapped IPv6
            "0.0.0.0",          // "this host"
            "[::]",             // the IPv6 unspecified address
        ]
    )
    func loopbackIsRefused(host: String) {
        #expect(PrivateNetworkGuard.isBlocked(host: host), "\(host) should be refused")
    }

    @Test(
        "Private and non-routable ranges are refused",
        arguments: [
            "10.0.0.1",             // RFC 1918
            "10.255.255.255",
            "172.16.0.1",           // RFC 1918, bottom of the range
            "172.31.255.254",       // and the top of it
            "192.168.1.1",          // RFC 1918, the router everyone has
            "100.64.0.1",           // CGNAT
            "100.127.255.255",
            "169.254.169.254",      // link-local — the cloud metadata address
            "192.0.0.1",            // IETF protocol assignments
            "198.18.0.1",           // benchmarking
            "224.0.0.1",            // multicast
            "255.255.255.255",      // broadcast
            "[fe80::1]",            // IPv6 link-local
            "[fc00::1]",            // IPv6 unique-local
            "[fd12:3456::1]",       // the half of fc00::/7 that's actually used
            "[ff02::1]",            // IPv6 multicast
            "[64:ff9b::7f00:1]",    // NAT64, wrapping 127.0.0.1
        ]
    )
    func privateRangesAreRefused(host: String) {
        #expect(PrivateNetworkGuard.isBlocked(host: host), "\(host) should be refused")
    }

    @Test("A zone index doesn't smuggle a link-local address past the check")
    func zoneIndexIsStripped() {
        #expect(PrivateNetworkGuard.isBlocked(host: "fe80::1%en0"))
    }

    @Test("172.32 and 172.15 are public — the RFC 1918 range is /12, not /8")
    func adjacentRangesAreAllowed() {
        #expect(!PrivateNetworkGuard.isBlocked(host: "172.32.0.1"))
        #expect(!PrivateNetworkGuard.isBlocked(host: "172.15.0.1"))
        #expect(!PrivateNetworkGuard.isBlocked(host: "100.63.255.255"))
        #expect(!PrivateNetworkGuard.isBlocked(host: "100.128.0.1"))
    }

    @Test("Ordinary public addresses are left alone")
    func publicAddressesAreAllowed() {
        #expect(!PrivateNetworkGuard.isBlocked(host: "93.184.216.34"))
        #expect(!PrivateNetworkGuard.isBlocked(host: "1.1.1.1"))
        #expect(!PrivateNetworkGuard.isBlocked(host: "[2606:4700:4700::1111]"))
    }

    // MARK: - Names

    @Test(
        "Names that can only mean something on this network are refused",
        arguments: [
            "localhost",            // no dot, and the resolver's own special case
            "router",               // an unqualified name is whatever the resolver says
            "nas.local",            // mDNS
            "printer.LOCAL",        // case doesn't rescue it
            "api.internal",
            "thing.home.arpa",
            "app.localhost",
            "",
        ]
    )
    func localNamesAreRefused(host: String) {
        #expect(PrivateNetworkGuard.isBlocked(host: host), "\(host) should be refused")
    }

    @Test("Ordinary public names are left alone")
    func publicNamesAreAllowed() {
        #expect(!PrivateNetworkGuard.isBlocked(host: "example.com"))
        #expect(!PrivateNetworkGuard.isBlocked(host: "www.theguardian.com"))
        // A rooted FQDN is still an FQDN.
        #expect(!PrivateNetworkGuard.isBlocked(host: "example.com."))
        // `.localdomain` is not `.local`; suffix matching has to respect the dot.
        #expect(!PrivateNetworkGuard.isBlocked(host: "example.localdomain"))
    }

    // MARK: - URLs

    @Test("The transport rule still applies, and names the scheme it got")
    func cleartextIsRefused() throws {
        #expect(throws: ExtractionError.insecureArticleLink("http")) {
            try PrivateNetworkGuard.validateWithoutResolving(try url("http://example.com/post"))
        }
    }

    @Test("An https URL at a private address is refused, and names the host")
    func privateURLIsRefused() throws {
        #expect(throws: ExtractionError.privateAddress("192.168.1.1")) {
            try PrivateNetworkGuard.validateWithoutResolving(try url("https://192.168.1.1/setup.cgi"))
        }
    }

    @Test("An ordinary article URL passes")
    func publicURLPasses() throws {
        try PrivateNetworkGuard.validateWithoutResolving(try url("https://example.com/post"))
        // The resolving form agrees. A numeric host is answered from the string,
        // so this still doesn't reach the network.
        try PrivateNetworkGuard.validateBlocking(try url("https://93.184.216.34/post"))
    }

    @Test("The resolving form refuses the numeric shorthands too")
    func resolvingFormRefusesShorthand() throws {
        #expect(throws: ExtractionError.privateAddress("2130706433")) {
            try PrivateNetworkGuard.validateBlocking(try url("https://2130706433/admin"))
        }
    }

    // MARK: - Redirects

    /// The delegate answers through a completion handler rather than a return
    /// value, and it answers synchronously — so this is a box, not a wait.
    private final class Answer: @unchecked Sendable {
        var request: URLRequest?
        var answered = false
    }

    private func redirectDecision(to target: String) throws -> URLRequest? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let policy = PublicHostRedirectPolicy()
        let task = session.dataTask(with: try url("https://evil.example/post"))
        let response = try #require(HTTPURLResponse(
            url: try url("https://evil.example/post"),
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": target]
        ))

        let answer = Answer()
        policy.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: try url(target))
        ) { request in
            answer.request = request
            answer.answered = true
        }
        #expect(answer.answered, "the policy has to answer, or the task hangs")
        return answer.request
    }

    @Test(
        "A redirect into the local network is refused rather than followed",
        arguments: [
            "http://192.168.1.1/setup.cgi?reboot=1",  // the LAN case
            "http://127.0.0.1:8080/admin",            // the loopback case
            "https://127.0.0.1/admin",                // https doesn't make it public
            "http://example.com/elsewhere",           // cleartext is refused on its own
            "https://nas.local/",                     // and so is an mDNS name
        ]
    )
    func privateRedirectsAreRefused(target: String) throws {
        #expect(try redirectDecision(to: target) == nil, "\(target) should not be followed")
    }

    @Test("An ordinary redirect is still followed")
    func publicRedirectIsFollowed() throws {
        let decision = try redirectDecision(to: "https://93.184.216.34/canonical")
        #expect(decision?.url?.absoluteString == "https://93.184.216.34/canonical")
    }

    // MARK: - The policy as `URLSession` sees it

    /// **The test that matters most here.** Everything above calls the delegate
    /// method directly, which proves what it decides but not that anything asks
    /// it — and a delegate method whose signature doesn't match the selector
    /// `URLSession` looks for compiles perfectly and is then never called, which
    /// is precisely how this bug would come back. This drives a real redirect
    /// through a real `URLSession` and asserts the hop was refused.
    @Test("URLSession actually consults the policy, and honours a refusal", .serialized)
    func sessionConsultsThePolicy() async throws {
        defer { StubURLProtocol.reset() }
        let loopback = try url("http://127.0.0.1:8080/admin")
        StubURLProtocol.install { request in
            request.url.host() == "evil.example"
                ? .redirect(to: loopback)
                : .ok("<html>the LAN device answered</html>")
        }

        let session = StubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let policy = PublicHostRedirectPolicy()
        let (_, response) = try await session.data(
            for: URLRequest(url: try url("https://evil.example/post")),
            delegate: policy
        )

        // The chain stopped at the redirect instead of following it, so what
        // comes back is the 302 — and the loopback address was never requested.
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 302)
        #expect(!StubURLProtocol.requests.contains { $0.url.host() == "127.0.0.1" })
        // And the policy kept the host, so the reader can say which one.
        #expect(policy.refusedHost == "127.0.0.1")
    }

    @Test("A redirect the policy allows is followed to its target", .serialized)
    func allowedRedirectIsFollowed() async throws {
        defer { StubURLProtocol.reset() }
        let canonical = try url("https://93.184.216.34/canonical")
        StubURLProtocol.install { request in
            request.url.host() == "example.com"
                ? .redirect(to: canonical)
                : .ok("<html>the article</html>")
        }

        let session = StubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let policy = PublicHostRedirectPolicy()
        let (data, response) = try await session.data(
            for: URLRequest(url: try url("https://example.com/post")),
            delegate: policy
        )

        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("the article"))
        #expect(StubURLProtocol.requests.contains { $0.url == canonical })
        #expect(policy.refusedHost == nil, "nothing was refused, so nothing to report")
    }

    // MARK: - What the reader shows

    /// The reader puts `error.localizedDescription` in the bar above the bottom
    /// bar and leaves the original article readable. That only says anything
    /// useful if the `LocalizedError` conformance survives the bridge — an error
    /// that doesn't carry one degrades to "The operation couldn't be completed",
    /// which tells the user nothing about why the fetch didn't happen.
    @Test("A refusal reaches the reader as a sentence naming the reason")
    func refusalsAreExplained() {
        let blocked = ExtractionError.privateAddress("192.168.1.1").localizedDescription
        #expect(blocked.contains("192.168.1.1"), "the user should be told which host")
        #expect(blocked.contains("private or local address"))
        #expect(!blocked.contains("couldn't be completed"))

        let redirected = ExtractionError.blockedRedirect("192.168.1.1").localizedDescription
        #expect(redirected.contains("192.168.1.1"), "the user should be told where it went")
        #expect(redirected.contains("redirected"))
        #expect(!redirected.contains("couldn't be completed"))

        // The article's own link and a service address the user typed are
        // different mistakes and must not share a sentence — "that service
        // address" means nothing to someone who only tapped Full Text.
        let link = ExtractionError.insecureArticleLink("http").localizedDescription
        #expect(link.contains("article"))
        #expect(!link.contains("service address"))
        #expect(ExtractionError.insecureScheme("http").localizedDescription.contains("service address"))

        // A refusal with nothing useful to name still has to read as a sentence.
        #expect(!ExtractionError.blockedRedirect("").localizedDescription.contains("()"))
        #expect(!ExtractionError.privateAddress("").localizedDescription.contains("()"))
    }

    // MARK: - The extractor

    @Test("The local extractor refuses a private article URL before fetching anything")
    @MainActor
    func extractorRefusesPrivateArticleURL() async throws {
        let extractor = LocalReadabilityExtractor(
            library: ReadabilityLibrary(session: StubURLProtocol.makeSession()),
            session: StubURLProtocol.makeSession()
        )
        await #expect(throws: ExtractionError.privateAddress("192.168.1.1")) {
            try await extractor.extract(from: try url("https://192.168.1.1/post"))
        }
    }

    @Test("And still refuses cleartext, naming the scheme")
    @MainActor
    func extractorRefusesCleartext() async throws {
        let extractor = LocalReadabilityExtractor(
            library: ReadabilityLibrary(session: StubURLProtocol.makeSession()),
            session: StubURLProtocol.makeSession()
        )
        await #expect(throws: ExtractionError.insecureArticleLink("http")) {
            try await extractor.extract(from: try url("http://example.com/post"))
        }
    }
}
