//
//  RemoteExtractionServiceTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The three supplemental extractors.
///
/// Every response fixture here was recorded off the dev instance rather than
/// written by hand — including the three *failure* shapes, which turned out to
/// disagree with each other completely: Full-Text RSS answers 200 with an empty
/// `content`, Mercury with `{"error", "message", "failed"}`, and readability-js
/// with `{"error", "details"}`. All three have to come out of here as one error.
@Suite("Remote extraction services", .serialized)
struct RemoteExtractionServiceTests {

    private let articleURL = URL(
        string: "https://arstechnica.com/ai/2026/08/hank-green-found-the-ai-problem-that-youtube-labels-cant-catch/"
    )!

    private func service(
        _ kind: FullTextService,
        base: String = "https://service.example.com",
        apiKey: String? = nil
    ) throws -> RemoteExtractionService {
        try RemoteExtractionService(
            service: kind,
            baseURL: URL(string: base)!,
            apiKey: apiKey,
            session: StubURLProtocol.makeSession()
        )
    }

    // MARK: - Request shapes

    @Test("Full-Text RSS is a GET to extract.php asking for JSON")
    func fiveFiltersRequest() throws {
        let request = try service(.fiveFilters).request(for: articleURL)
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!

        #expect(request.httpMethod == nil || request.httpMethod == "GET")
        #expect(components.path == "/extract.php")
        #expect(components.queryItems?.first { $0.name == "url" }?.value == articleURL.absoluteString)
        #expect(components.queryItems?.first { $0.name == "format" }?.value == "json")
    }

    @Test("Mercury is a GET to /parser with only the url")
    func mercuryRequest() throws {
        let request = try service(.mercury).request(for: articleURL)
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!

        #expect(components.path == "/parser")
        #expect(components.queryItems?.map(\.name) == ["url"])
    }

    @Test("readability-js is a POST of JSON to the root")
    func readabilityJSRequest() throws {
        let request = try service(.readabilityJS).request(for: articleURL)

        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.url?.absoluteString == "https://service.example.com")

        let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
        #expect(body == ["url": articleURL.absoluteString])
    }

    /// A copy hosted under a subdirectory has to work without a special case.
    @Test("The service path is appended to whatever was configured")
    func honoursASubdirectory() throws {
        let request = try service(.fiveFilters, base: "https://example.com/tools/ftr")
            .request(for: articleURL)
        #expect(request.url?.path == "/tools/ftr/extract.php")
    }

    // MARK: - API key

    @Test("A Full-Text RSS key rides along, with the redirect suppressed")
    func fiveFiltersCarriesItsKey() throws {
        let request = try service(.fiveFilters, apiKey: "s3cret").request(for: articleURL)
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []

        #expect(items.first { $0.name == "key" }?.value == "s3cret")
        // Without this the service answers 302 to a URL carrying the key's
        // index and a hash, turning one request into two for no benefit here.
        #expect(items.first { $0.name == "key_redirect" }?.value == "0")
    }

    /// Neither of the other two accepts a key, and sending one anyway would
    /// leak a secret into a third party's logs for nothing.
    @Test("Mercury and readability-js never carry a key", arguments: [
        FullTextService.mercury, .readabilityJS
    ])
    func otherServicesDropTheKey(_ kind: FullTextService) throws {
        let built = try service(kind, apiKey: "s3cret")
        #expect(built.apiKey == nil)

        let request = try built.request(for: articleURL)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.query ?? ""
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(!query.contains("s3cret"))
        #expect(!body.contains("s3cret"))
    }

    // MARK: - Responses

    @Test("Full-Text RSS's content and author decode")
    func decodesFiveFilters() async throws {
        StubURLProtocol.install { _ in .ok(Fixture.data("extract-fivefilters")) }
        defer { StubURLProtocol.reset() }

        let article = try await service(.fiveFilters).extract(from: articleURL)
        #expect(article.html.count > 10_000)
        #expect(article.title?.hasPrefix("Hank Green") == true)
        #expect(article.byline == "Nate Anderson")
    }

    @Test("Mercury's content decodes, and its null author isn't an empty string")
    func decodesMercury() async throws {
        StubURLProtocol.install { _ in .ok(Fixture.data("extract-mercury")) }
        defer { StubURLProtocol.reset() }

        let article = try await service(.mercury).extract(from: articleURL)
        #expect(!article.html.isEmpty)
        #expect(article.byline == nil)
    }

    /// readability-js is the one that calls the author `byline`.
    @Test("readability-js's byline decodes as the author")
    func decodesReadabilityJS() async throws {
        StubURLProtocol.install { _ in .ok(Fixture.data("extract-readabilityjs")) }
        defer { StubURLProtocol.reset() }

        let article = try await service(.readabilityJS).extract(from: articleURL)
        #expect(!article.html.isEmpty)
        #expect(article.byline == "Nate Anderson")
    }

    @Test("All three no-article shapes come out as one error", arguments: [
        (FullTextService.fiveFilters, "extract-fivefilters-notfound"),
        (.mercury, "extract-mercury-notfound"),
        (.readabilityJS, "extract-readabilityjs-notfound"),
    ])
    func emptyContentIsAFailure(_ kind: FullTextService, _ fixture: String) async throws {
        StubURLProtocol.install { _ in .ok(Fixture.data(fixture)) }
        defer { StubURLProtocol.reset() }

        await #expect(throws: ExtractionError.noArticleFound) {
            try await service(kind).extract(from: articleURL)
        }
    }

    @Test("A non-2xx is surfaced rather than decoded")
    func httpFailure() async throws {
        StubURLProtocol.install { _ in .status(502, "bad gateway") }
        defer { StubURLProtocol.reset() }

        await #expect(throws: ExtractionError.httpFailure(status: 502)) {
            try await service(.mercury).extract(from: articleURL)
        }
    }

    @Test("Something that isn't JSON is a malformed response, not a crash")
    func malformedResponse() async throws {
        StubURLProtocol.install { _ in .ok("<html>not json</html>") }
        defer { StubURLProtocol.reset() }

        await #expect(throws: (any Error).self) {
            try await service(.mercury).extract(from: articleURL)
        }
    }

    // MARK: - Transport

    /// The same rule the account and the settings layer apply, enforced again
    /// where the request is actually built.
    @Test("An http service address is refused")
    func refusesInsecureService() {
        #expect(throws: ExtractionError.insecureScheme("http")) {
            try RemoteExtractionService(
                service: .mercury,
                baseURL: URL(string: "http://service.example.com")!
            )
        }
    }

    @Test("An http article URL is refused too")
    func refusesInsecureArticle() async throws {
        await #expect(throws: ExtractionError.insecureScheme("http")) {
            try await service(.mercury).extract(from: URL(string: "http://example.com/a")!)
        }
    }
}
