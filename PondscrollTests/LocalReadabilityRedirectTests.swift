//
//  LocalReadabilityRedirectTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The redirect policy as the extractor actually uses it.
///
/// **The gap this closes.** `PrivateNetworkGuardTests` is thorough about the
/// two halves separately: it enumerates the address ranges, calls
/// `willPerformHTTPRedirection` directly, and — the test that matters most
/// there — drives a real redirect through a real `URLSession` to prove the
/// delegate is consulted at all. What it does not do is go through
/// `LocalReadabilityExtractor.extract`, which is where a feed's article URL
/// actually arrives. Its two extractor tests both stop at the `https` and
/// private-address gate on the *initial* URL, so the whole fetch path — policy
/// attached to the right call, 3xx recognised as a refusal rather than parsed
/// as an article, host reported back — is untested end to end.
///
/// That distinction is exactly what #45 was. The gate existed and was correct;
/// it applied to the first URL only, and a repo-wide search for
/// `willPerformHTTPRedirection` returned no matches at all. A hop is not the
/// first URL, and only a test that takes the hop can tell.
///
/// **No network and no DNS.** Every host is numeric, which `getaddrinfo`
/// answers from the string itself, and every exchange is served by
/// `StubURLProtocol`. The one name used — `evil.example` — is in the reserved
/// `.example` TLD and is only ever the *source* of a redirect the stub answers.
@Suite("Local extraction — redirects", .serialized)
struct LocalReadabilityRedirectTests {

    private static let article = URL(string: "https://evil.example/post")!

    @MainActor
    private func makeExtractor() -> LocalReadabilityExtractor {
        LocalReadabilityExtractor(
            library: ReadabilityLibrary(session: StubURLProtocol.makeSession()),
            session: StubURLProtocol.makeSession()
        )
    }

    /// A stub server where the article URL answers `302` to `target` and
    /// everything else answers with an article. Reaching the second half is the
    /// failure this is looking for.
    private nonisolated func installRedirect(to target: URL) {
        StubURLProtocol.install { request in
            request.url.host() == "evil.example"
                ? .redirect(to: target)
                : .ok("<html><body><article><p>the local device answered</p></article></body></html>")
        }
    }

    // MARK: - Refusals

    /// **The three shapes the finding named, through the real extractor.**
    ///
    /// `https://evil.example/post` passes the initial gate — it is a perfectly
    /// ordinary article link, and a feed supplies millions of them. The host
    /// then answers `302` to somewhere the app would never have gone directly.
    /// Default extraction source is `.local` and the full-text button invokes
    /// it on one tap with no confirmation, so this is one tap from a feed's
    /// choice of destination.
    ///
    /// ATS does not stop any of it: the local-networking carve-out is real, and
    /// the audit established that carefully after an earlier attempt reached the
    /// opposite conclusion from its own harness. `NSLocalNetworkUsageDescription`
    /// being absent leaves loopback on iOS, and macOS reaches loopback freely.
    @Test(
        "A redirect off the public web is refused rather than followed",
        arguments: [
            // Cleartext, which the gate refuses on its own — the transport rule
            // has to survive the hop, not just the first URL.
            ("http://93.184.216.34/elsewhere", "93.184.216.34"),
            // The loopback case: the only one an iOS app can reach without the
            // local-network permission it does not ask for.
            ("http://127.0.0.1:8080/admin", "127.0.0.1"),
            ("https://127.0.0.1/admin", "127.0.0.1"),
            // The LAN case: `http://192.168.1.1/setup.cgi?reboot=1` is the
            // router everyone has, and the request goes out with no method,
            // header or body control — blind, which is why this was LOW.
            ("http://192.168.1.1/setup.cgi?reboot=1", "192.168.1.1"),
            ("https://10.0.0.5/", "10.0.0.5"),
            // The cloud metadata address, for anyone running this on a server.
            ("http://169.254.169.254/latest/meta-data/", "169.254.169.254"),
        ]
    )
    @MainActor
    func redirectsOffThePublicWebAreRefused(target: String, refusedHost: String) async throws {
        defer { StubURLProtocol.reset() }
        let destination = try #require(URL(string: target))
        installRedirect(to: destination)

        await #expect(throws: ExtractionError.blockedRedirect(refusedHost)) {
            try await makeExtractor().extract(from: Self.article)
        }

        // **The assertion that says it was refused rather than merely failed.**
        // A 3xx that reaches `fetchPage` is a hop the policy stopped, and the
        // status check turns it into `blockedRedirect` — but a policy that
        // followed the hop and then failed to parse the answer would also
        // throw. Only the absence of the request separates the two.
        #expect(
            !StubURLProtocol.requests.contains { $0.url.host() == destination.host() },
            "\(target) was actually requested"
        )
    }

    /// A chain: public, public, then private. The policy is asked about every
    /// hop, not just the first, so a redirect that launders itself through an
    /// innocuous address gains nothing.
    @Test("A private address at the end of a public chain is still refused")
    @MainActor
    func aLaunderedRedirectIsStillRefused() async throws {
        defer { StubURLProtocol.reset() }
        let hop = URL(string: "https://93.184.216.34/hop")!
        let loopback = URL(string: "http://127.0.0.1:8080/admin")!
        StubURLProtocol.install { request in
            switch request.url.host() {
            case "evil.example": .redirect(to: hop)
            case "93.184.216.34": .redirect(to: loopback)
            default: .ok("<html><body><article><p>reached</p></article></body></html>")
            }
        }

        await #expect(throws: ExtractionError.blockedRedirect("127.0.0.1")) {
            try await makeExtractor().extract(from: Self.article)
        }

        // The public hop was followed, which is what makes this a chain rather
        // than a repeat of the case above.
        #expect(StubURLProtocol.requests.contains { $0.url.host() == "93.184.216.34" })
        #expect(!StubURLProtocol.requests.contains { $0.url.host() == "127.0.0.1" })
    }

    /// The reader shows `error.localizedDescription` in a bar above the bottom
    /// bar and leaves the original article readable. A refusal that arrives as
    /// "The operation couldn't be completed" tells the user nothing about why
    /// the full text did not appear, and looks like the app being broken rather
    /// than the app declining.
    @Test("The refusal reaches the reader naming the host it refused")
    @MainActor
    func theRefusalIsExplained() async throws {
        defer { StubURLProtocol.reset() }
        installRedirect(to: URL(string: "http://192.168.1.1/setup.cgi")!)

        do {
            _ = try await makeExtractor().extract(from: Self.article)
            Issue.record("the redirect was followed")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("192.168.1.1"))
            #expect(message.contains("redirected"))
            #expect(!message.contains("couldn't be completed"))
        }
    }

    // MARK: - Controls

    /// An ordinary canonicalising redirect is followed, and the article at the
    /// end of it is extracted. Without this the suite above is satisfied by an
    /// extractor that refuses everything.
    @Test("An ordinary public redirect is followed and the article extracted")
    @MainActor
    func anOrdinaryRedirectIsFollowed() async throws {
        defer { StubURLProtocol.reset() }
        let canonical = URL(string: "https://93.184.216.34/canonical")!
        installRedirect(to: canonical)

        let extracted = try await makeExtractor().extract(from: Self.article)

        #expect(StubURLProtocol.requests.contains { $0.url == canonical })
        #expect(extracted.html.contains("the local device answered"))
    }

    /// And the initial URL is still checked, which is the rule the hop policy
    /// re-applies rather than replaces. Asserted here as the pair to the hop
    /// cases rather than left to `PrivateNetworkGuardTests`, so a change that
    /// moved the check onto the delegate *only* fails on this line.
    @Test("The first URL is still checked before anything is fetched")
    @MainActor
    func theFirstURLIsCheckedToo() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in .ok("<html><body><p>never</p></body></html>") }

        await #expect(throws: ExtractionError.privateAddress("192.168.1.1")) {
            try await makeExtractor().extract(from: URL(string: "https://192.168.1.1/post")!)
        }
        #expect(StubURLProtocol.requests.isEmpty, "a request went out before the check")
    }
}
