//
//  GReaderClientTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The client driven end to end against `StubURLProtocol`.
///
/// Serialized because the stub's request log is static — `URLSession` builds the
/// protocol instances, so there's nowhere to inject per-test state.
@Suite("GReader client", .serialized)
struct GReaderClientTests {

    private static let serverURL = URL(string: "https://rss.pickysysadmin.ca")!

    private func makeClient() throws -> GReaderClient {
        try GReaderClient(
            credentials: GReaderCredentials(
                serverURL: Self.serverURL,
                username: "claude",
                password: "api-password"
            ),
            session: StubURLProtocol.makeSession()
        )
    }

    /// Answers `ClientLogin` and `token` from fixtures and everything else from
    /// `responses`, keyed by the trailing path component(s).
    private func installRoutes(_ responses: [String: StubExchange]) {
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            if request.path.hasSuffix("/reader/api/0/token") {
                return .ok(Fixture.data("edit-token", extension: "txt"))
            }
            for (suffix, exchange) in responses where request.path.hasSuffix(suffix) {
                return exchange
            }
            return .status(404, "unrouted: \(request.path)")
        }
    }

    // MARK: Construction

    @Test("A non-https server is rejected before any request is made")
    func insecureServerRejectedAtInit() {
        #expect(throws: GReaderError.insecureScheme("http")) {
            try GReaderClient(
                credentials: GReaderCredentials(
                    serverURL: URL(string: "http://rss.pickysysadmin.ca")!,
                    username: "claude",
                    password: "api-password"
                ),
                session: StubURLProtocol.makeSession()
            )
        }
    }

    // MARK: Authentication

    @Test("The Auth line is picked out of the ClientLogin response")
    func authTokenParsing() {
        let body = Fixture.data("client-login", extension: "txt")
        #expect(GReaderClient.parseAuthToken(from: body, mimeType: "text/plain")
                == "claude/0000000000000000000000000000000000000000")
    }

    @Test("A ClientLogin response without an Auth line yields nil")
    func authTokenParsingRejectsIncompleteResponse() {
        #expect(GReaderClient.parseAuthToken(from: Data("SID=x\nLSID=null\n".utf8), mimeType: "text/plain") == nil)
        #expect(GReaderClient.parseAuthToken(from: Data("Auth=\n".utf8), mimeType: "text/plain") == nil)
        #expect(GReaderClient.parseAuthToken(from: Data(), mimeType: "text/plain") == nil)
    }

    // THREAT-MODEL I26
    @Test("An Auth line inside an HTML error page is not a token")
    func authTokenParsingRejectsMarkup() {
        // A 200 answering a login with a web page that happens to quote the
        // protocol. Scanning it for a prefix produced a real `Authorization:
        // GoogleLogin auth=INJECTED` header on every following request, and the
        // user was told their password was wrong.
        let page = Data("<html><body><pre>Auth=INJECTED</pre></body></html>".utf8)
        #expect(GReaderClient.parseAuthToken(from: page, mimeType: "text/html") == nil)
        #expect(GReaderClient.parseAuthToken(from: page, mimeType: "text/html; charset=utf-8") == nil)
        #expect(GReaderClient.parseAuthToken(from: page, mimeType: "application/json") == nil)
    }

    @Test("A response with no declared type is still read")
    func authTokenParsingAcceptsUndeclaredType() {
        // The field isn't required and the lineage predates anyone being careful
        // about it. Only a type that positively contradicts key-value text is
        // refused.
        let body = Data("Auth=token\n".utf8)
        #expect(GReaderClient.parseAuthToken(from: body, mimeType: nil) == "token")
        #expect(
            GReaderClient.parseAuthToken(from: body, mimeType: "application/octet-stream")
                == "token"
        )
    }

    // THREAT-MODEL I26
    @Test("An absurd auth token is refused rather than sent on every request")
    func authTokenParsingRejectsOversizedToken() {
        let huge = String(repeating: "A", count: GReaderClient.maxTokenCharacters + 1)
        #expect(
            GReaderClient.parseAuthToken(from: Data("Auth=\(huge)\n".utf8), mimeType: "text/plain")
                == nil
        )
        let atLimit = String(repeating: "A", count: GReaderClient.maxTokenCharacters)
        #expect(
            GReaderClient.parseAuthToken(
                from: Data("Auth=\(atLimit)\n".utf8),
                mimeType: "text/plain"
            ) == atLimit
        )
    }

    @Test("Bad credentials surface as an authentication failure")
    func rejectedLoginThrows() async throws {
        StubURLProtocol.install { _ in .status(401, "Unauthorized!") }
        let client = try makeClient()

        await #expect(throws: GReaderError.authenticationFailed) {
            try await client.authenticate()
        }
    }

    @Test("The first call logs in, and later calls reuse the token")
    func loginHappensOnceAndTokenIsReused() async throws {
        installRoutes(["subscription/list": .ok(Fixture.data("subscription-list"))])
        let client = try makeClient()

        _ = try await client.subscriptions()
        _ = try await client.subscriptions()

        let logins = StubURLProtocol.requests.filter { $0.path.hasSuffix("ClientLogin") }
        #expect(logins.count == 1)

        let listCalls = StubURLProtocol.requests.filter { $0.path.hasSuffix("subscription/list") }
        #expect(listCalls.count == 2)
        #expect(listCalls.allSatisfy {
            $0.authorization == "GoogleLogin auth=claude/0000000000000000000000000000000000000000"
        })
    }

    @Test("Concurrent first calls share a single login")
    func concurrentCallsShareOneLogin() async throws {
        installRoutes([
            "subscription/list": .ok(Fixture.data("subscription-list")),
            "tag/list": .ok(Fixture.data("tag-list")),
        ])
        let client = try makeClient()

        async let subscriptions = client.subscriptions()
        async let tags = client.tags()
        _ = try await (subscriptions, tags)

        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("ClientLogin") }.count == 1)
    }

    @Test("A 401 triggers a re-login and one retry")
    func unauthorizedTriggersReauthentication() async throws {
        // The stub answers the first subscription/list with 401 and the second
        // with real data, which is the shape of an expired session.
        let attempts = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            return attempts.next() == 0
                ? .status(401, "Unauthorized!")
                : .ok(Fixture.data("subscription-list"))
        }
        let client = try makeClient()

        let subscriptions = try await client.subscriptions()
        #expect(subscriptions.count == 3)
        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("ClientLogin") }.count == 2)
    }

    @Test("A second 401 gives up rather than looping")
    func repeatedUnauthorizedGivesUp() async throws {
        StubURLProtocol.install { request in
            request.path.hasSuffix("accounts/ClientLogin")
                ? .ok(Fixture.data("client-login", extension: "txt"))
                : .status(401, "Unauthorized!")
        }
        let client = try makeClient()

        await #expect(throws: GReaderError.unauthorized) {
            _ = try await client.subscriptions()
        }
        // Login, request, re-login, request — and then stop.
        #expect(StubURLProtocol.requests.count == 4)
    }

    @Test("A 401 after a redirect blames the address, not the account")
    func redirectedUnauthorizedIsReportedAsSuch() async throws {
        // A FreshRSS that 302s inside itself — a moved path, a trailing slash,
        // a canonical host — hard-fails sync, because CFNetwork strips
        // `Authorization` on every hop and the redirected request arrives
        // unauthenticated. What the user used to see was "the session expired
        // and could not be renewed", which is a sentence about their password.
        let hops = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            // The hop lands on the moved path and *that* answers 401, which is
            // what the header being stripped looks like from here.
            return hops.next() == 0
                ? .redirect(to: URL(string: "https://rss.example.com/moved/subscription/list")!)
                : .status(401, "Unauthorized!")
        }
        let client = try makeClient()

        await #expect(throws: GReaderError.redirectedAndUnauthorized(host: "rss.example.com")) {
            _ = try await client.subscriptions()
        }
        // And it stops there. Re-fetching the tokens cannot fix a header that
        // the next hop will strip again, so there is no second attempt.
        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("ClientLogin") }.count == 1)
    }

    @Test("A 401 with no redirect still re-authenticates rather than blaming the address")
    func plainUnauthorizedIsUnchanged() async throws {
        // The guard above must not swallow the ordinary expired-session path.
        StubURLProtocol.install { request in
            request.path.hasSuffix("accounts/ClientLogin")
                ? .ok(Fixture.data("client-login", extension: "txt"))
                : .status(401, "Unauthorized!")
        }
        let client = try makeClient()

        await #expect(throws: GReaderError.unauthorized) {
            _ = try await client.subscriptions()
        }
    }

    @Test("A 403 carrying a bad-token header refreshes the tokens and retries")
    func badTokenHeaderTriggersRefresh() async throws {
        // FreshRSS answers 401 for a stale edit token — verified against the dev
        // instance — but the Google Reader lineage documents 400/403 with this
        // header, and a server that does must not silently lose the mutation.
        let attempts = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            if request.path.hasSuffix("/reader/api/0/token") {
                return .ok(Fixture.data("edit-token", extension: "txt"))
            }
            return attempts.next() == 0
                ? StubExchange(
                    status: 403,
                    body: Data("Unauthorized!".utf8),
                    headers: ["google-bad-token": "true"]
                  )
                : .ok("OK")
        }
        let client = try makeClient()

        try await client.setRead(["tag:google.com,2005:reader/item/00065840df55c158"], isRead: true)

        // Two edit-token fetches: the cached one is discarded on the refusal.
        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("/token") }.count == 2)
        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("edit-tag") }.count == 2)
    }

    @Test("A 403 without a bad-token header is a plain failure, not a retry")
    func plainForbiddenDoesNotRetry() async throws {
        installRoutes(["subscription/list": .status(403, "Forbidden")])
        let client = try makeClient()

        await #expect(throws: GReaderError.httpFailure(status: 403)) {
            _ = try await client.subscriptions()
        }
        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("ClientLogin") }.count == 1)
    }

    // MARK: Reads

    @Test("Server errors surface with their status")
    func serverErrorSurfaces() async throws {
        installRoutes(["subscription/list": .status(503, "down for maintenance")])
        let client = try makeClient()

        await #expect(throws: GReaderError.httpFailure(status: 503)) {
            _ = try await client.subscriptions()
        }
    }

    @Test("A garbage body is reported as a malformed response")
    func malformedBodySurfaces() async throws {
        installRoutes(["subscription/list": .ok("<html>login page</html>")])
        let client = try makeClient()

        await #expect(throws: GReaderError.self) {
            _ = try await client.subscriptions()
        }
    }

    @Test("Category names with punctuation are escaped on the wire")
    func categoryStreamIsEscapedInRequests() async throws {
        installRoutes(["stream/items/ids": .ok(Fixture.data("ids-empty"))])
        let client = try makeClient()

        _ = try await client.itemIDs(
            in: .category("Category&3"),
            excluding: .read,
            limit: 50,
            continuation: nil
        )

        let idsRequest = try #require(
            StubURLProtocol.requests.last { $0.path.hasSuffix("stream/items/ids") }
        )
        let query = try #require(idsRequest.query)
        #expect(query.contains("s=user%2F-%2Flabel%2FCategory%263"))
        #expect(query.contains("xt=user%2F-%2Fstate%2Fcom.google%2Fread"))
        #expect(query.contains("n=50"))
        #expect(!query.contains("c="))
    }

    @Test("Paging follows continuations until one is absent")
    func pagingFollowsContinuations() async throws {
        let page = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            return switch page.next() {
            case 0: .ok(Fixture.data("ids-page1"))
            case 1: .ok(Fixture.data("ids-page2"))
            default: .ok(Fixture.data("ids-final"))
            }
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 3)
        let ids = pull.ids

        // 3 + 3 from the paged fixtures, then 10 from the terminating one.
        #expect(ids.count == 16)
        #expect(Set(ids).count == 16)
        #expect(ids.allSatisfy { $0.hasPrefix(ItemIdentifier.longPrefix) })
        #expect(!pull.isTruncated)

        let idRequests = StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }
        #expect(idRequests.count == 3)
        #expect(idRequests[0].query?.contains("c=") == false)
        #expect(idRequests[1].query?.contains("c=1785885508354390") == true)
        #expect(idRequests[2].query?.contains("c=1785885508354387") == true)
    }

    @Test("An empty stream stops after one page")
    func emptyStreamStopsImmediately() async throws {
        installRoutes(["stream/items/ids": .ok(Fixture.data("ids-empty"))])
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .category("Category&3"), excluding: .read)
        #expect(pull.ids.isEmpty)
        #expect(!pull.isTruncated)
        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }.count == 1)
    }

    @Test("A repeated continuation ends paging instead of spinning")
    func repeatedContinuationTerminates() async throws {
        // A server that keeps echoing the same cursor would otherwise loop
        // forever, quietly burning the user's battery on a background sync.
        installRoutes(["stream/items/ids": .ok(Fixture.data("ids-page1"))])
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 3)
        #expect(pull.ids.count == 6)
        #expect(!pull.isTruncated)
        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }.count == 2)
    }

    // THREAT-MODEL I20, I21
    @Test("Paging stops at the ceiling and says the list is truncated")
    func pagingStopsAtMaximum() async throws {
        // Two pages, each with a fresh continuation, so nothing but the ceiling
        // can end this — which is the point.
        let page = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            return page.next() == 0
                ? .ok(Fixture.data("ids-page1"))
                : .ok(Fixture.data("ids-page2"))
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(
            in: .readingList,
            excluding: .read,
            pageSize: 3,
            maximum: 5
        )

        // Six ids came back for a ceiling of five — a server is free to ignore
        // `n`, so the overshoot is trimmed rather than trusted.
        #expect(pull.ids.count == 5)
        #expect(pull.isTruncated)

        // The second request asks for 2, not 3: the ceiling caps `n` so the
        // server isn't asked for ids that would be discarded.
        let idRequests = StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }
        #expect(idRequests.count == 2)
        #expect(idRequests[0].query?.contains("n=3") == true)
        #expect(idRequests[1].query?.contains("n=2") == true)
    }

    @Test("Unparseable ids with a rotating cursor end paging instead of spinning")
    func unparseableIDsTerminatePaging() async throws {
        // The page is structurally valid and decodes cleanly; every id is one
        // `ItemIdentifier.canonical` refuses. `ids.count` never moves, so a
        // ceiling denominated in accepted ids can never be reached — the loop
        // has to notice the lack of progress instead.
        let page = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            // A fresh cursor each time, so the repeated-continuation guard
            // never fires.
            let cursor = page.next()
            return .ok(#"{"itemRefs":[{"id":"not-a-number"}],"continuation":"c\#(cursor)"}"#)
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 3)

        #expect(pull.ids.isEmpty)
        #expect(pull.discardedIDs == 1)
        // The server still claims more, so the list is incomplete — which is
        // what keeps read-by-absence from marking the whole cache read.
        #expect(pull.isTruncated)
        let idRequests = StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }
        #expect(idRequests.count == 1)
    }

    @Test("A page that mixes parseable and unparseable ids keeps paging")
    func partiallyParseablePageIsProgress() async throws {
        // One usable id is progress, so this must not trip the stall guard —
        // servers do send ids in forms this client doesn't store.
        let page = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            let index = page.next()
            let refs = #"{"id":"not-a-number"},{"id":"\#(1000 + index)"}"#
            return index < 2
                ? .ok(#"{"itemRefs":[\#(refs)],"continuation":"c\#(index)"}"#)
                : .ok(#"{"itemRefs":[\#(refs)]}"#)
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(in: .readingList, excluding: .read, pageSize: 3)

        #expect(pull.ids.count == 3)
        #expect(pull.discardedIDs == 3)
        #expect(!pull.isTruncated)
        let idRequests = StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }
        #expect(idRequests.count == 3)
    }

    // THREAT-MODEL I21
    @Test("Paging is bounded by requests, not only by accepted ids")
    func pagingIsBoundedByRequestCount() async throws {
        // Every page yields exactly one accepted id out of a full page's worth,
        // so the ceiling is 20 pulls away while each request still costs a
        // round trip. `maximum / pageSize * requestBudgetMultiplier + 2` is
        // what stops it — the multiplier is slack for an honest server's short
        // pages, and this is the shape it must still bound.
        let page = LockedCounter()
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            let index = page.next()
            return .ok(#"{"itemRefs":[{"id":"\#(2000 + index)"}],"continuation":"c\#(index)"}"#)
        }
        let client = try makeClient()

        let pull = try await client.allItemIDs(
            in: .readingList,
            excluding: .read,
            pageSize: 5,
            maximum: 20
        )

        // 20 / 5 * 4 + 2.
        let ceiling = 20 / 5 * GReaderClient.requestBudgetMultiplier + 2
        #expect(ceiling == 18)
        let idRequests = StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/ids") }
        #expect(idRequests.count == ceiling)
        #expect(pull.ids.count == ceiling)
        #expect(pull.isTruncated)
    }

    @Test("Ids are always requested newest-first")
    func idsRequestSendsNewestFirstRanking() async throws {
        installRoutes(["stream/items/ids": .ok(Fixture.data("ids-empty"))])
        let client = try makeClient()

        _ = try await client.allItemIDs(in: .readingList, excluding: .read)

        let request = try #require(
            StubURLProtocol.requests.last { $0.path.hasSuffix("stream/items/ids") }
        )
        // Without this a truncated pull would keep the oldest ids and drop the
        // newest — the opposite of what the user wants.
        #expect(request.query?.contains("r=n") == true)
    }

    @Test("An ids request carries ot only when a caller asks for one")
    func idsRequestSendsOtOnlyWhenBounded() async throws {
        installRoutes(["stream/items/ids": .ok(Fixture.data("ids-empty"))])
        let client = try makeClient()

        // The unread pull, which must never be bounded — see the note on
        // `itemIDs`. An `ot` here would silently drop unread articles.
        _ = try await client.allItemIDs(in: .readingList, excluding: .read)
        var request = try #require(
            StubURLProtocol.requests.last { $0.path.hasSuffix("stream/items/ids") }
        )
        #expect(request.query?.contains("ot=") == false)

        // The read backfill, which is the one call that passes it. Whole seconds:
        // not every GReader server parses a fractional timestamp.
        let bound = Date(timeIntervalSince1970: 1_700_000_000.75)
        _ = try await client.allItemIDs(in: .readingList, excluding: nil, newerThan: bound)
        request = try #require(
            StubURLProtocol.requests.last { $0.path.hasSuffix("stream/items/ids") }
        )
        #expect(request.query?.contains("ot=1700000000") == true)
    }

    @Test("Contents are requested as repeated i= parameters")
    func contentsUsesRepeatedIDParameters() async throws {
        installRoutes(["stream/items/contents": .ok(Fixture.data("contents"))])
        let client = try makeClient()

        let items = try await client.contents(ids: [
            "tag:google.com,2005:reader/item/00065840df55c158",
            "tag:google.com,2005:reader/item/00065840df55c157",
        ])
        #expect(items.count == 3)

        let request = try #require(
            StubURLProtocol.requests.last { $0.path.hasSuffix("stream/items/contents") }
        )
        #expect(request.method == "POST")
        #expect(request.bodyPairs.filter { $0.0 == "i" }.count == 2)
        // No edit token: this is a read dressed up as a POST for body length.
        #expect(!request.bodyString.contains("T="))
    }

    @Test("Contents requests are batched at 100 ids")
    func contentsBatchesAtOneHundred() async throws {
        installRoutes(["stream/items/contents": .ok(Fixture.data("contents"))])
        let client = try makeClient()

        let ids = (1...250).map { "tag:google.com,2005:reader/item/\(String(format: "%016x", $0))" }
        _ = try await client.contents(ids: ids)

        let requests = StubURLProtocol.requests.filter { $0.path.hasSuffix("stream/items/contents") }
        #expect(requests.count == 3)
        #expect(requests.map { $0.bodyPairs.filter { $0.0 == "i" }.count } == [100, 100, 50])
    }

    @Test("An empty id list makes no request at all")
    func emptyContentsMakesNoRequest() async throws {
        installRoutes([:])
        let client = try makeClient()

        let items = try await client.contents(ids: [])
        #expect(items.isEmpty)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    // MARK: Mutations

    @Test("Marking read adds the read state and carries an edit token")
    func setReadAddsState() async throws {
        installRoutes(["edit-tag": .ok("OK")])
        let client = try makeClient()

        try await client.setRead(["tag:google.com,2005:reader/item/00065840df55c158"], isRead: true)

        let request = try #require(StubURLProtocol.requests.last { $0.path.hasSuffix("edit-tag") })
        #expect(request.method == "POST")
        #expect(request.bodyString.contains("a=user%2F-%2Fstate%2Fcom.google%2Fread"))
        #expect(!request.bodyString.contains("r=user%2F-%2Fstate"))
        #expect(request.bodyString.hasSuffix("&T=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))
    }

    @Test("Marking unread removes the read state")
    func setUnreadRemovesState() async throws {
        installRoutes(["edit-tag": .ok("OK")])
        let client = try makeClient()

        try await client.setRead(["tag:google.com,2005:reader/item/00065840df55c158"], isRead: false)

        let request = try #require(StubURLProtocol.requests.last { $0.path.hasSuffix("edit-tag") })
        #expect(request.bodyString.contains("r=user%2F-%2Fstate%2Fcom.google%2Fread"))
        #expect(!request.bodyString.contains("a=user%2F-%2Fstate"))
    }

    @Test("The edit token is fetched once and reused")
    func editTokenIsFetchedOnce() async throws {
        installRoutes(["edit-tag": .ok("OK")])
        let client = try makeClient()

        try await client.setRead(["a"], isRead: true)
        try await client.setRead(["b"], isRead: true)

        #expect(StubURLProtocol.requests.filter { $0.path.hasSuffix("/token") }.count == 1)
    }

    @Test("Marking read is batched like contents")
    func setReadBatches() async throws {
        installRoutes(["edit-tag": .ok("OK")])
        let client = try makeClient()

        try await client.setRead((1...150).map(String.init), isRead: true)

        let requests = StubURLProtocol.requests.filter { $0.path.hasSuffix("edit-tag") }
        #expect(requests.count == 2)
        #expect(requests.map { $0.bodyPairs.filter { $0.0 == "i" }.count } == [100, 50])
    }

    @Test("An empty id list is not sent as a mutation")
    func emptySetReadMakesNoRequest() async throws {
        installRoutes([:])
        let client = try makeClient()

        try await client.setRead([], isRead: true)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    @Test("mark-all-as-read sends nanoseconds, not microseconds")
    func markAllAsReadUsesNanoseconds() async throws {
        // This is the one timestamp in the API that isn't microseconds. Getting
        // it wrong marks nothing at all and looks like a no-op.
        installRoutes(["mark-all-as-read": .ok("OK")])
        let client = try makeClient()

        let cutoff = Date(timeIntervalSince1970: 1_785_885_508)
        try await client.markAllAsRead(in: .category("Category,2"), olderThan: cutoff)

        let request = try #require(
            StubURLProtocol.requests.last { $0.path.hasSuffix("mark-all-as-read") }
        )
        #expect(request.bodyString.contains("ts=1785885508000000000"))
        #expect(request.bodyString.contains("s=user%2F-%2Flabel%2FCategory%2C2"))
        #expect(request.bodyString.contains("T="))
    }

    @Test(
        "A far-future or non-finite cutoff saturates instead of trapping",
        arguments: [Date(timeIntervalSince1970: 1e18), Date(timeIntervalSince1970: .infinity)]
    )
    func markAllAsReadSaturatesOutOfRangeCutoff(_ cutoff: Date) async throws {
        // The cutoff comes from a server-supplied crawl time. `Int64(_:)` traps
        // rather than throwing past 2262-04-11, and the durable operation queue
        // replays that crash on every launch — so this must not trap.
        installRoutes(["mark-all-as-read": .ok("OK")])
        let client = try makeClient()

        try await client.markAllAsRead(in: .category("Category,2"), olderThan: cutoff)

        let request = try #require(
            StubURLProtocol.requests.last { $0.path.hasSuffix("mark-all-as-read") }
        )
        #expect(request.bodyString.contains("ts=\(Int64.max)"))
    }

    @Test("A missing edit token blocks the mutation")
    func missingEditTokenThrows() async throws {
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            if request.path.hasSuffix("/reader/api/0/token") { return .ok("") }
            return .ok("OK")
        }
        let client = try makeClient()

        await #expect(throws: GReaderError.missingEditToken) {
            try await client.setRead(["a"], isRead: true)
        }
    }

    // THREAT-MODEL I26
    @Test("An absurd edit token blocks the mutation instead of riding every one")
    func oversizedEditTokenThrows() async throws {
        // Cached for the actor's lifetime and percent-encoded into every
        // mutation body, so without a cap a 4 MB `/token` answer is paid for on
        // every write until relaunch.
        let huge = String(repeating: "T", count: GReaderClient.maxTokenCharacters + 1)
        StubURLProtocol.install { request in
            if request.path.hasSuffix("accounts/ClientLogin") {
                return .ok(Fixture.data("client-login", extension: "txt"))
            }
            if request.path.hasSuffix("/reader/api/0/token") { return .ok(huge) }
            return .ok("OK")
        }
        let client = try makeClient()

        await #expect(throws: GReaderError.missingEditToken) {
            try await client.setRead(["a"], isRead: true)
        }
        #expect(!StubURLProtocol.requests.contains { $0.path.hasSuffix("edit-tag") })
    }

    @Test("A login answered with a web page is a server fault, not a bad password")
    func loginWithMarkupBodyIsNotAnAuthFailure() async throws {
        StubURLProtocol.install { _ in
            StubExchange(
                status: 200,
                body: Data("<html><body><pre>Auth=INJECTED</pre></body></html>".utf8),
                headers: ["Content-Type": "text/html; charset=utf-8"]
            )
        }
        let client = try makeClient()

        await #expect(throws: GReaderError.httpFailure(status: 200)) {
            _ = try await client.subscriptions()
        }
        // The point of the whole check: nothing scraped out of the markup was
        // ever sent as a credential.
        #expect(
            !StubURLProtocol.requests.contains {
                $0.authorization?.contains("INJECTED") == true
            }
        )
    }
}

