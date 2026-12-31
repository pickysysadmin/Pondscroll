//
//  BoundedResponseTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The ceiling on an extraction body.
///
/// `ItemDTO.contentHTML` bounds what a *feed* sends, and this bounds what the
/// page at the feed's link sends — the other half of the same argument, and the
/// one #42's cap never reached. Everything here runs against a small `limit:`
/// rather than the shipping 16 MB, so the behaviour is asserted without
/// allocating the thing being refused.
@Suite("A bounded response body", .serialized)
nonisolated struct BoundedResponseTests {

    private let url = URL(string: "https://publisher.example.com/article")!

    private func request() -> URLRequest { URLRequest(url: url) }

    // MARK: - The budget

    @Test("A body under the budget arrives whole")
    func underTheBudgetPassesThrough() async throws {
        defer { StubURLProtocol.reset() }
        let page = String(repeating: "a", count: 900)
        StubURLProtocol.install { _ in .ok(page) }

        let (data, http) = try await BoundedResponse.data(
            for: request(),
            on: StubURLProtocol.makeSession(),
            limit: 1_000
        )

        #expect(http.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == page)
    }

    /// The enforcement, as distinct from the shortcut. No `Content-Length`, so
    /// nothing declares the size and the only thing that can stop it is the
    /// count kept while reading.
    // THREAT-MODEL I16
    @Test("A body over the budget is refused while it streams")
    func overTheBudgetIsRefusedWhileStreaming() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in
            StubExchange(status: 200, body: Data(repeating: 0x61, count: 5_000))
        }

        await #expect(throws: ExtractionError.responseTooLarge(megabytes: 0)) {
            try await BoundedResponse.data(
                for: request(),
                on: StubURLProtocol.makeSession(),
                limit: 1_000
            )
        }
    }

    /// The shortcut: an honest server that says how big it is gets turned down
    /// before its body is read at all. The body here is deliberately *small*, so
    /// a pass could only come from the header check having fired.
    @Test("A declared length over the budget is refused before the body is read")
    func declaredLengthIsRefusedUpFront() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in
            StubExchange(
                status: 200,
                body: Data(repeating: 0x61, count: 10),
                headers: ["Content-Length": "999999999"]
            )
        }

        await #expect(throws: ExtractionError.responseTooLarge(megabytes: 0)) {
            try await BoundedResponse.data(
                for: request(),
                on: StubURLProtocol.makeSession(),
                limit: 1_000
            )
        }
    }

    /// And the header is never *trusted* — a server that understates its length
    /// is caught by the same count that catches one which declares nothing.
    /// This is why both checks exist rather than only the cheap one.
    @Test("A lying Content-Length does not buy passage")
    func understatedLengthIsStillRefused() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in
            StubExchange(
                status: 200,
                body: Data(repeating: 0x61, count: 5_000),
                headers: ["Content-Length": "10"]
            )
        }

        await #expect(throws: ExtractionError.responseTooLarge(megabytes: 0)) {
            try await BoundedResponse.data(
                for: request(),
                on: StubURLProtocol.makeSession(),
                limit: 1_000
            )
        }
    }

    // THREAT-MODEL I16
    @Test("The shipping ceiling is the one the extractors get")
    func theShippingCeilingIsSixteenMegabytes() {
        #expect(BoundedResponse.maximumBytes == 16 * 1_024 * 1_024)
    }

    // MARK: - Wired to the extractors

    /// The remote path goes through the budget, asserted without building a
    /// 16 MB fixture: the service declares a length past the ceiling and the
    /// error surfaces as the reader's, not as a decode failure.
    // THREAT-MODEL I30
    @Test("A remote service cannot hand back an unbounded body")
    func remoteServiceIsBounded() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in
            StubExchange(
                status: 200,
                body: Data(#"{"content":"<p>x</p>"}"#.utf8),
                headers: ["Content-Length": "999999999"]
            )
        }

        let service = try RemoteExtractionService(
            service: .fiveFilters,
            baseURL: URL(string: "https://service.example.com")!,
            apiKey: "key",
            session: StubURLProtocol.makeSession()
        )

        await #expect(throws: ExtractionError.responseTooLarge(megabytes: 16)) {
            try await service.extract(from: url)
        }
    }
}
