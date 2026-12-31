//
//  HostileServerTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import SwiftData
@testable import Pondscroll

/// The hostile-server rule (#135, docs/notes/08-hostile-servers.md): the parts
/// `scripts/check-network-rules.sh` and its two neighbours can't see.
@Suite("Hostile servers", .serialized)
struct HostileServerTests {

    private nonisolated static let server = "https://rss.example.com"

    private func makeClient() throws -> GReaderClient {
        try GReaderClient(
            credentials: GReaderCredentials(
                serverURL: URL(string: Self.server)!, username: "claude", password: "api-password"
            ),
            session: StubURLProtocol.makeSession()
        )
    }

    /// Signs in as usual and answers everything else with `answer`.
    private func install(_ answer: @escaping @Sendable (RecordedRequest) -> StubExchange) {
        StubURLProtocol.install { request in
            request.path.hasSuffix("accounts/ClientLogin")
                ? .ok(Fixture.data("client-login", extension: "txt"))
                : answer(request)
        }
    }

    // MARK: - Bounded sync reads

    /// The body is a complete, valid answer, so a pass can only come from the
    /// limit, and nothing of it may be returned.
    // THREAT-MODEL I35
    @Test("A sync answer past its limit throws rather than returning a part")
    func oversizedListThrows() async throws {
        defer { StubURLProtocol.reset() }
        var body = Data(#"{"subscriptions": []}"#.utf8)
        body.append(Data(repeating: 0x20, count: GReaderClient.maxResponseBytes))
        install { [body] _ in .ok(body) }
        let client = try makeClient()

        await #expect(throws: GReaderError.responseTooLarge(megabytes: 32)) {
            _ = try await client.subscriptions()
        }
    }

    // THREAT-MODEL I35
    @Test("A declared length past the limit is refused, for each kind of answer")
    func declaredLengths() async throws {
        defer { StubURLProtocol.reset() }
        let client = try makeClient()
        let tooLong = String(GReaderClient.maxContentsResponseBytes + 1)
        let id = Sample.itemID(1)

        // Article bodies get more room than a list does.
        install { _ in
            StubExchange(body: Data(#"{"items": []}"#.utf8), headers: ["Content-Length": tooLong])
        }
        await #expect(throws: GReaderError.responseTooLarge(megabytes: 256)) {
            _ = try await client.contents(ids: [id])
        }

        StubURLProtocol.install { _ in
            StubExchange(body: Data("Auth=x\n".utf8), headers: ["Content-Length": "2000000"])
        }
        await #expect(throws: GReaderError.responseTooLarge(megabytes: 1)) {
            try await makeClient().authenticate()
        }
    }

    /// The largest answers that are real: a list a hundred times a busy one,
    /// and a batch of 100 articles with their images inside the text.
    @Test("The limits leave room for the largest real answers")
    func limitsAreGenerous() {
        // `{"id":"tag:google.com,2005:reader/item/00065840df55c158"},`
        #expect(GReaderClient.maxResponseBytes > 25_000 * 60 * 10)
        #expect(GReaderClient.maxContentsResponseBytes > GReaderClient.contentsBatchSize * 2_000_000)
    }

    @Test("A cancelled read ends, even one cancelled before it starts")
    func cancelledReadEnds() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in .ok("late") }
        let session = StubURLProtocol.makeSession()

        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await BoundedResponse.data(for: URLRequest(url: URL(string: Self.server)!), on: session)
        }
        task.cancel()

        await #expect(throws: (any Error).self) { try await task.value }
    }

    // MARK: - Redirects

    // THREAT-MODEL I37
    @Test("A login goes to no other origin", arguments: [
        "https://elsewhere.example.com/api", "https://rss.example.com:8443/api", "http://rss.example.com/api",
    ])
    func loginStaysOnItsOrigin(target: String) async throws {
        defer { StubURLProtocol.reset() }
        let destination = URL(string: target)!
        StubURLProtocol.install { request in
            request.url == destination
                ? .ok(Fixture.data("client-login", extension: "txt"))
                : .redirect(to: destination, status: 307)
        }

        await #expect(throws: GReaderError.redirectRefused(host: destination.host()!)) {
            try await makeClient().authenticate()
        }
        #expect(StubURLProtocol.requests.count == 1)
    }

    @Test("A login still follows its own server to another path")
    func loginFollowsItsOwnServer() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            request.path == "/moved"
                ? .ok(Fixture.data("client-login", extension: "txt"))
                : .redirect(to: URL(string: Self.server + "/moved")!)
        }
        try await makeClient().authenticate()
    }

    // THREAT-MODEL I37
    @Test("A sync request isn't followed to plain http")
    func syncRefusesPlainHTTP() async throws {
        defer { StubURLProtocol.reset() }
        install { request in
            request.url.scheme == "http"
                ? .ok(Fixture.data("subscription-list"))
                : .redirect(to: URL(string: "http://192.168.1.5/list")!)
        }
        let client = try makeClient()

        await #expect(throws: GReaderError.redirectRefused(host: "192.168.1.5")) {
            _ = try await client.subscriptions()
        }
        #expect(!StubURLProtocol.requests.contains { $0.url.scheme == "http" })
    }

    // THREAT-MODEL I37
    @Test("An extraction service isn't followed to plain http")
    func serviceRefusesPlainHTTP() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { request in
            request.url.scheme == "http"
                ? .ok(#"{"content":"<p>x</p>"}"#)
                : .redirect(to: URL(string: "http://192.168.1.5/")!)
        }
        let service = try RemoteExtractionService(
            service: .fiveFilters,
            baseURL: URL(string: "https://service.example.com")!,
            apiKey: "key",
            session: StubURLProtocol.makeSession()
        )

        await #expect(throws: ExtractionError.httpFailure(status: 302)) {
            _ = try await service.extract(from: URL(string: "https://publisher.example.com/a")!)
        }
        #expect(StubURLProtocol.requests.count == 1)
    }

    // MARK: - Sessions

    // THREAT-MODEL I36
    @Test("The app's session keeps no cookies, cache or credentials")
    func sessionKeepsNothing() {
        let configuration = URLSession.keepingNothing.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
    }

    /// `SECURITY.md` promises it on every request (#136). The page and the image
    /// go to publishers; the rest are here because they share the session.
    // THREAT-MODEL I36
    @Test("Every kind of request asks for Global Privacy Control")
    func requestsAskForPrivacy() async throws {
        defer { StubURLProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession.makeKeepingNothing(configuration)
        StubURLProtocol.install { request in
            request.path.hasSuffix("accounts/ClientLogin")
                ? .ok(Fixture.data("client-login", extension: "txt"))
                : .status(404)
        }
        // Numeric, so nothing is looked up.
        let page = URL(string: "https://93.184.216.34/post")!
        let store = try makeTestStore()
        try await store.replaceFeeds(from: [
            Sample.subscription(id: "feed/2", iconURL: "https://rss.example.com/f.php?h=abc")
        ])

        _ = try? await LocalReadabilityExtractor(session: session).extract(from: page)
        _ = await ImageTextCounter(session: session).wordCount(in: [page.appending(path: "a.png")])
        _ = try? await RemoteExtractionService(
            service: .fiveFilters, baseURL: URL(string: "https://service.example.com")!,
            apiKey: "key", session: session
        ).extract(from: page)
        _ = await FaviconLoader(feeds: store, session: session)
            .fetchMissing(for: try await store.feeds(), from: "rss.example.com")
        _ = try? await GReaderClient(
            credentials: GReaderCredentials(
                serverURL: URL(string: Self.server)!, username: "claude", password: "api-password"
            ),
            session: session
        ).subscriptions()

        let requests = StubURLProtocol.requests
        #expect(Set(requests.map(\.path)).isSuperset(of: ["/post", "/post/a.png", "/f.php"]))
        #expect(requests.count == 6)
        for request in requests {
            #expect(request.headers["Sec-GPC"] == "1", "\(request.url)")
        }
    }

    /// A publisher that sets a cookie and redirects still loads, and what it
    /// set isn't there for the next article.
    // THREAT-MODEL I36
    @Test("An article page's cookies are its own")
    func articleCookiesAreItsOwn() throws {
        let base = URLSession.keepingNothing
        let first = base.withOwnCookies()
        let second = base.withOwnCookies()
        defer {
            first.invalidateAndCancel()
            second.invalidateAndCancel()
        }
        let jar = try #require(first.configuration.httpCookieStorage)
        let other = try #require(second.configuration.httpCookieStorage)
        let page = URL(string: "https://publisher.example.com/")!
        jar.setCookie(try #require(HTTPCookie(properties: [
            .name: "seen", .value: "1", .domain: "publisher.example.com", .path: "/",
        ])))

        #expect(jar.cookies(for: page)?.count == 1)
        #expect(other.cookies(for: page)?.isEmpty == true)
        #expect(HTTPCookieStorage.shared.cookies(for: page)?.isEmpty != false)
        #expect(first.configuration.urlCache == nil)
    }

    // MARK: - One origin

    // THREAT-MODEL I37
    @Test("An address with a part that can't be read has no origin", arguments: [
        "https://rss.example.com:99999999999999999999/", "https://rss.example.com:80000/",
        "https://rss.example.com:0/", "https://a..b/", "https://a%2eb/", "ftp://rss.example.com/", "https:///x", "",
    ])
    func unclearAddresses(address: String) {
        #expect(WebOrigin(address) == nil)
    }

    @Test("Spellings of one origin are the same")
    func sameOrigins() throws {
        let origin = try #require(WebOrigin("https://rss.example.com/api"))
        for same in ["https://RSS.example.com.", "https://rss.example.com:443/x", "https://u@rss.example.com:/"] {
            #expect(origin.isSame(as: WebOrigin(same)), "\(same)")
        }
        for other in ["http://rss.example.com", "https://rss.example.com:8443", "https://a.rss.example.com"] {
            #expect(!origin.isSame(as: WebOrigin(other)), "\(other)")
        }
        #expect(!origin.isSame(as: nil))
    }

    /// `URL.port` is nil for this one, so it used to pass for the server's own.
    @Test("An unreadable port isn't the default one")
    func unreadablePort() throws {
        guard let url = URL(string: "https://rss.example.com:99999999999999999999/f.php") else { return }
        #expect(!FaviconLoader.matches(authority: "rss.example.com", url: url))
        #expect(ServiceKeyHost.of(url) == nil)
        #expect(throws: GReaderError.self) { try GReaderEndpoint(serverURL: url) }
    }

    /// Saved keys are pinned to this text, so it can't change.
    @Test("A key's pin is still written the way it was")
    func pinFormat() {
        #expect(ServiceKeyHost.of(URL(string: "https://Service.example.com/ftr")) == "service.example.com")
        #expect(ServiceKeyHost.of(URL(string: "https://service.example.com:443/")) == "service.example.com:443")
    }

    // MARK: - Numbers

    // THREAT-MODEL I23
    @Test("A stored number that would trap leaves the setting at its default", arguments: [
        Double.nan, .infinity, -.infinity, 1e300, -1e300,
    ])
    func impossibleStoredNumbers(value: Double) {
        let storage = InMemorySettingsStore()
        for key in [AppSettings.Key.wordsPerMinute, AppSettings.Key.retentionDays] {
            storage.setDouble(value, forKey: key)
        }
        if value.isNaN { storage.setDouble(value, forKey: AppSettings.Key.fontSize) }
        let untouched = AppSettings(storage: InMemorySettingsStore())

        let settings = AppSettings(storage: storage)

        #expect(settings.wordsPerMinute == ReadingSpeed.default)
        #expect(settings.retentionPolicy == untouched.retentionPolicy)
        #expect(settings.fontSize == AppSettings.defaultFontSize)
    }

    // MARK: - Paged store reads

    // THREAT-MODEL I38
    @Test("Pages cover every row once, even as rows stop matching")
    func pagesCoverEveryRow() throws {
        let context = ModelContext(try PondscrollSchema.container(inMemory: true))
        for number in 1...25 {
            context.insert(try #require(Article(PreparedItem(Sample.item(id: Sample.itemID(Int64(number)))))))
        }
        try context.save()

        var seen: [String] = []
        let largest = try context.forEachPage(matching: #Predicate<Article> { !$0.isRead }, size: 10) { page in
            for article in page {
                seen.append(article.id)
                article.isRead = true
            }
        }

        #expect(largest == 10)
        #expect(seen.count == 25)
        #expect(Set(seen).count == 25)
    }

    /// More rows than one page, all with the same date, so only the id orders
    /// them. A match on the last page has to be found, and none twice.
    @Test("A search reads past its first page")
    func searchPages() async throws {
        let store = try makeTestStore()
        let count = 1_100
        try await store.upsert((1...count).map { number in
            Sample.item(
                id: Sample.itemID(Int64(number)),
                title: "Untitled",
                body: number % 100 == 0 ? "<p>a passkey story</p>" : "<p>other</p>"
            )
        })

        let all = try await store.rows(matching: ArticleQuery(readFilter: .all, searchText: "passkey"))
        #expect(all.count == 11)
        #expect(Set(all.map(\.id)).count == 11)

        let some = try await store.rows(matching: ArticleQuery(readFilter: .all, searchText: "passkey", limit: 3))
        #expect(some.map(\.id) == Array(all.map(\.id).prefix(3)))
        #expect(try await store.unreadIDs(inScope: .all).count == count)
    }
}
