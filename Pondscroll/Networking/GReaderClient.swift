//
//  GReaderClient.swift
//  Pondscroll
//

import Foundation

/// The result of following continuations for a stream's ids.
///
/// A bare `[String]` can't say whether the list is the whole stream or the first
/// `maximum` of it, and that distinction is load-bearing: the sync engine's
/// read-by-absence pass treats "not in this list" as "read on the server", which
/// is only true when the list is complete.
nonisolated struct ItemIDList: Sendable, Equatable {
    /// Long form, in the order the server returned them — newest first, because
    /// every ids request sends `r=n`.
    let ids: [String]

    /// True when paging stopped short of the end of the stream — at the
    /// caller's ceiling, or because the server stopped handing back ids this
    /// client can parse — so ids the stream holds are missing from `ids`.
    let isTruncated: Bool

    /// Ids the server sent that `ItemIdentifier.canonical` refused. Non-zero is
    /// an interop mismatch worth telling the user about: the ids are dropped,
    /// and enough of them stops the pull.
    let discardedIDs: Int

    init(ids: [String], isTruncated: Bool, discardedIDs: Int = 0) {
        self.ids = ids
        self.isTruncated = isTruncated
        self.discardedIDs = discardedIDs
    }

    static let empty = ItemIDList(ids: [], isTruncated: false)
}

/// The FreshRSS surface the rest of the app depends on.
///
/// Chunk 3's sync engine talks to this rather than to `GReaderClient` directly,
/// so its tests can drive a mock through the same calls.
nonisolated protocol GReaderAPI: Sendable {
    /// Forces a `ClientLogin` round trip. Used by Settings to validate an
    /// account before saving it; ordinary calls authenticate lazily.
    func authenticate() async throws

    func userInfo() async throws -> UserInfoDTO
    func subscriptions() async throws -> [SubscriptionDTO]
    func tags() async throws -> [TagDTO]

    // There is deliberately no `unread-count` call. The endpoint cannot stand
    // in for an ids pull — one article read and one arriving leaves its total
    // unchanged — so nothing here may be built on it. See the note on
    // `SyncEngine.pullUnreadIDs`.

    /// One page of item ids. `nil` continuation means the first page.
    ///
    /// `newerThan` is the `ot` bound and is **nil for every unread pull**. See
    /// the note on the implementation for the one call that passes it.
    func itemIDs(
        in stream: StreamID,
        excluding: StreamID?,
        limit: Int,
        continuation: String?,
        newerThan: Date?
    ) async throws -> ItemIDsDTO

    /// Every id in a stream, following continuations until the stream ends or
    /// `maximum` ids have been collected — whichever comes first.
    func allItemIDs(
        in stream: StreamID,
        excluding: StreamID?,
        pageSize: Int,
        maximum: Int,
        newerThan: Date?
    ) async throws -> ItemIDList

    /// Article bodies. Ids may be in either form; batching is handled internally.
    func contents(ids: [String]) async throws -> [ItemDTO]

    func setRead(_ ids: [String], isRead: Bool) async throws

    /// Marks a stream read up to `date`. There is deliberately no default for
    /// `date` — see the note on the implementation.
    func markAllAsRead(in stream: StreamID, olderThan date: Date) async throws
}

/// Talks to one FreshRSS server over the Google Reader compatible API.
///
/// An actor because it caches two tokens that must not be refreshed twice
/// concurrently. Everything below the token handling is stateless.
actor GReaderClient: GReaderAPI {

    /// FreshRSS caps `n` at 1000; asking for more silently returns 1000.
    static let defaultPageSize = 1000

    /// `stream/items/contents` takes repeated `i=` params. 100 keeps the POST
    /// body well inside any proxy's limits while still cutting round trips hard.
    static let contentsBatchSize = 100

    /// Ceiling on ids collected in one pull, per BazQux's recommendation — an
    /// account can hold a million unread items and paging all of them would
    /// spend the user's battery to no purpose. Combined with `r=n` this keeps
    /// the newest ids, which is what makes a truncated pull tolerable.
    static let maxUnreadIDs = 25_000

    /// Ceiling on the read backfill, deliberately far below `maxUnreadIDs`.
    ///
    /// The unread pull is a correctness guarantee and earns its ceiling; this one
    /// is a convenience that fills in the `all` view, so it gets a budget rather
    /// than a best effort. It is also the *only* bound when the policy is
    /// `always`, which has no `ot` to narrow it.
    static let maxReadBackfillIDs = 2_000

    /// How far short of `n=` a server's pages may fall before the request cap,
    /// rather than the id ceiling, is what ends a pull.
    ///
    /// Four means a server filling pages a quarter of the way still reaches the
    /// ceiling. See `allItemIDs`, which is the only thing that reads it: this is
    /// the slack that separates an honest short page from a server holding the
    /// count still, and #44 is the issue that got the ratio wrong in the tight
    /// direction.
    static let requestBudgetMultiplier = 4

    /// Response headers that mean "your token is stale", across the servers that
    /// bother to send one. FreshRSS sends the first (verified against
    /// `rss.pickysysadmin.ca`); the Google Reader and BazQux docs describe the second.
    static let badTokenHeaders = ["google-bad-token", "x-reader-google-bad-token"]

    private let endpoint: GReaderEndpoint
    private let credentials: GReaderCredentials
    private let session: URLSession

    /// `Auth=` from `ClientLogin`. Long-lived; only invalidated by a 401.
    private var authToken: String?

    /// The `T=` value every mutation must carry. Short-lived by design.
    private var editToken: String?

    /// In-flight login, so concurrent first calls share one round trip.
    private var loginTask: Task<String, Error>?

    init(credentials: GReaderCredentials, session: URLSession = .keepingNothing) throws {
        self.endpoint = try GReaderEndpoint(serverURL: credentials.serverURL)
        self.credentials = credentials
        self.session = session
    }

    // MARK: - Authentication

    func authenticate() async throws {
        authToken = nil
        editToken = nil
        _ = try await currentAuthToken()
    }

    private func currentAuthToken() async throws -> String {
        if let authToken { return authToken }
        if let loginTask { return try await loginTask.value }

        let task = Task { try await self.performLogin() }
        loginTask = task
        defer { loginTask = nil }

        let token = try await task.value
        authToken = token
        return token
    }

    private func performLogin() async throws -> String {
        let request = endpoint.clientLogin(
            username: credentials.username,
            password: credentials.password
        )
        // The username and password are in the body, and a 307 or 308 sends the
        // body again to wherever it points. So a login goes only to the origin
        // in Settings (#135). A server that has moved doesn't sync either way:
        // the calls that follow would lose their token to the same redirect.
        let origin = request.url.flatMap { WebOrigin($0) }
        let recorder = RedirectRecorder { url in
            WebOrigin(url)?.isSame(as: origin) ?? false
        }
        let (data, response) = try await bounded(
            request, recorder: recorder, limit: Self.maxTokenResponseBytes
        )
        let status = response.statusCode

        guard (200..<300).contains(status) else {
            // 401/403 here means bad credentials, not an expired session.
            throw status == 401 || status == 403
                ? GReaderError.authenticationFailed
                : GReaderError.httpFailure(status: status)
        }
        guard let token = Self.parseAuthToken(from: data, mimeType: response.mimeType) else {
            // A 2xx that carries no usable `Auth=` line is a broken or
            // misconfigured server, not a rejected password — say so, rather
            // than sending the user to re-check credentials that were fine.
            throw GReaderError.httpFailure(status: status)
        }
        return token
    }

    /// `ClientLogin` answers with `SID=…`, `LSID=…`, `Auth=…` on separate lines.
    /// Only the last one matters.
    ///
    /// **The content type is checked, because this scans for a prefix.** The
    /// body is `text/plain` key-value lines; searching an arbitrary document for
    /// `Auth=` finds one wherever it happens to appear — an HTML error page that
    /// quotes the protocol inside a `<pre>` block is enough, and produces
    /// `Authorization: GoogleLogin auth=<whatever was in the markup>` on every
    /// subsequent request. Nobody else can put it there, so there is no
    /// injection here; the cost is the diagnosis. The fabricated token fails,
    /// and the user is told their credentials were rejected when the truth is
    /// that their server answered a login with a web page.
    ///
    /// A server that sends no `Content-Type` at all is still accepted — the
    /// field is not required, and the lineage predates anyone being careful
    /// about it. What is refused is a type that positively says this is not
    /// key-value text.
    static func parseAuthToken(from data: Data, mimeType: String?) -> String? {
        if let mimeType {
            let type = mimeType.lowercased()
            guard type.hasPrefix("text/plain") || type.hasPrefix("application/octet-stream")
            else { return nil }
        }
        guard let body = String(data: data, encoding: .utf8) else { return nil }
        for line in body.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("Auth=") else { continue }
            let token = line.dropFirst("Auth=".count).trimmingCharacters(in: .whitespaces)
            guard !token.isEmpty, token.count <= maxTokenCharacters else { return nil }
            return token
        }
        return nil
    }

    /// The ceiling on either token.
    ///
    /// Both go out as request material on every call — the auth token in a
    /// header, the edit token percent-encoded into every mutation's body — and
    /// both are whatever the server's response happened to contain. A 4 MB
    /// `/token` body produced a 4,194,352-byte POST per batch, repeated for the
    /// lifetime of the actor, and percent-encoding trebles that where the bytes
    /// aren't unreserved. That is a server denying service to its own client, so
    /// there is nothing to defend against here — but no real token is anywhere
    /// near this, so a length check costs nothing and turns an unbounded
    /// condition into a clean failure.
    static let maxTokenCharacters = 8192

    private func currentEditToken() async throws -> String {
        if let editToken { return editToken }
        let data = try await authenticatedData(limit: Self.maxTokenResponseBytes) { _ in
            self.endpoint.get("token", json: false)
        }
        let token = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Bounded for the reason `maxTokenCharacters` documents: this is cached
        // for the actor's lifetime and sent as `T=` on every mutation, so an
        // absurd one is paid for on every write until the app relaunches.
        guard !token.isEmpty, token.count <= Self.maxTokenCharacters else {
            throw GReaderError.missingEditToken
        }
        editToken = token
        return token
    }

    // MARK: - Transport

    /// The most one answer may hold, in bytes (#135). Past it the read stops
    /// and the call throws, so a cut-off answer is never decoded, and sync
    /// stops before it can mark anything read or delete a feed.
    ///
    /// For the lists: ids, feeds and folders. A page of 1,000 ids is about
    /// 60 KB, and all 25,000 in one answer would be under 2 MB. This much is
    /// tens of thousands of feeds.
    static let maxResponseBytes = 32 * 1_024 * 1_024

    /// For a batch of article bodies, up to `contentsBatchSize` of them.
    ///
    /// Far above a real batch, because going over it stops sync until the
    /// server's answer changes. A full-text feed runs to tens of kilobytes an
    /// article, and one with its images inside the text to a few megabytes.
    static let maxContentsResponseBytes = 256 * 1_024 * 1_024

    /// For the sign-in and edit-token answers, which are a line or two. Room is
    /// left for an error page, so its status is what gets reported.
    static let maxTokenResponseBytes = 1_024 * 1_024

    /// Every request this client makes, bounded.
    private func bounded(
        _ request: URLRequest,
        recorder: RedirectRecorder,
        limit: Int
    ) async throws -> (Data, HTTPURLResponse) {
        let answer: (Data, HTTPURLResponse)
        do {
            answer = try await BoundedResponse.data(
                for: request, on: session, delegate: recorder, limit: limit
            )
        } catch ExtractionError.responseTooLarge(let megabytes) {
            throw GReaderError.responseTooLarge(megabytes: megabytes)
        } catch ExtractionError.malformedResponse(let detail) {
            throw GReaderError.malformedResponse(detail)
        }
        // A refused hop comes back as the redirect itself.
        if let host = recorder.refused { throw GReaderError.redirectRefused(host: host) }
        return answer
    }

    /// Runs a request with the auth header attached, refreshing both tokens and
    /// retrying exactly once when the server says a token was no good.
    ///
    /// The request is rebuilt on retry rather than reused, because a mutation's
    /// `T=` lives in the body and a stale one is precisely what caused the
    /// rejection.
    ///
    /// A 401 always counts. A 400 or 403 counts only when the response carries a
    /// bad-token header: FreshRSS answers 401 for every credential problem
    /// including a stale edit token, but the Google Reader lineage documents 400
    /// and 403 for the same condition, and paying one extra round trip on a
    /// server that does is cheaper than dropping the user's mutation.
    private func authenticatedData(
        needsEditToken: Bool = false,
        limit: Int = GReaderClient.maxResponseBytes,
        build: (String?) throws -> URLRequest
    ) async throws -> Data {
        var hasRetried = false

        while true {
            let auth = try await currentAuthToken()
            let edit = needsEditToken ? try await currentEditToken() : nil

            var request = try build(edit)
            request.setValue("GoogleLogin auth=\(auth)", forHTTPHeaderField: "Authorization")

            // Any https hop is followed, and re-attaching the header is
            // deliberately not this client's job. See `RedirectRecorder`.
            // Plain http is refused: the address in Settings has to be https,
            // and the system would allow http to a host on the local network.
            let recorder = RedirectRecorder { $0.scheme?.lowercased() == "https" }
            let (data, http) = try await bounded(request, recorder: recorder, limit: limit)
            let status = http.statusCode

            if Self.signalsStaleToken(status: status, response: http) {
                // A hop is a complete explanation for this 401, and re-fetching
                // the tokens cannot help: CFNetwork strips `Authorization` on
                // every redirect, so the retry arrives unauthenticated too and
                // the user is told their account was rejected. Reported as the
                // server-configuration problem it is, before the retry that
                // would bury it.
                if let host = recorder.redirectedTo {
                    throw GReaderError.redirectedAndUnauthorized(host: host)
                }
                guard !hasRetried else { throw GReaderError.unauthorized }
                hasRetried = true
                authToken = nil
                editToken = nil
                continue
            }
            guard (200..<300).contains(status) else {
                throw GReaderError.httpFailure(status: status)
            }
            return data
        }
    }

    /// Whether a response means "re-fetch your tokens and try again".
    static func signalsStaleToken(status: Int, response: HTTPURLResponse?) -> Bool {
        if status == 401 { return true }
        guard status == 400 || status == 403, let response else { return false }
        // `value(forHTTPHeaderField:)` is case-insensitive, which matters —
        // FreshRSS sends the header lowercased over HTTP/2.
        return badTokenHeaders.contains {
            response.value(forHTTPHeaderField: $0)?.lowercased() == "true"
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GReaderError.malformedResponse("\(type) — \(error.localizedDescription)")
        }
    }

    // MARK: - Reads

    func userInfo() async throws -> UserInfoDTO {
        let data = try await authenticatedData { _ in self.endpoint.get("user-info") }
        return try decode(UserInfoDTO.self, from: data)
    }

    func subscriptions() async throws -> [SubscriptionDTO] {
        let data = try await authenticatedData { _ in self.endpoint.get("subscription/list") }
        return try decode(SubscriptionListDTO.self, from: data).subscriptions
    }

    func tags() async throws -> [TagDTO] {
        let data = try await authenticatedData { _ in self.endpoint.get("tag/list") }
        return try decode(TagListDTO.self, from: data).tags
    }

    /// `newerThan` is `ot`, and it is used by exactly one caller.
    ///
    /// FreshRSS *does* honour it here — measured, because the guidance never
    /// establishes it. See `docs/references/02-PondscrollSyncBehaviour.md`.
    ///
    /// **Never pass it on an unread pull.** BazQux's guidance in
    /// `docs/references/01-SyncBestPractices.md` is emphatic and correct: an
    /// `ot`-bounded unread pull misses a newly subscribed feed's back catalogue,
    /// an article re-marked unread at any age, and anything a server-side filter
    /// moved back into the unread set. Every one of those is silent data loss.
    ///
    /// The read backfill is the exception the same document endorses, because
    /// what it loses is not data. A read article the bound misses is a gap in the
    /// `all` view — a convenience — and the id-diff that owns correctness runs
    /// separately and unbounded.
    func itemIDs(
        in stream: StreamID,
        excluding: StreamID? = nil,
        limit: Int = GReaderClient.defaultPageSize,
        continuation: String? = nil,
        newerThan: Date? = nil
    ) async throws -> ItemIDsDTO {
        let data = try await authenticatedData { _ in
            var query: [(String, String)] = [
                ("s", stream.rawValue),
                ("n", String(limit)),
                // Newest first, explicitly. Default ranking is unspecified across
                // GReader servers, and it's what makes a truncated pull safe —
                // truncating an oldest-first pull drops the ids the user
                // actually wants to see.
                ("r", "n"),
            ]
            if let excluding { query.append(("xt", excluding.rawValue)) }
            if let continuation { query.append(("c", continuation)) }
            // Whole seconds: `ot` is a Unix timestamp, and a fractional one is
            // not something every GReader server parses.
            if let newerThan {
                query.append(("ot", String(newerThan.epochUnits(perSecond: 1))))
            }
            return self.endpoint.get("stream/items/ids", query: query)
        }
        return try decode(ItemIDsDTO.self, from: data)
    }

    func allItemIDs(
        in stream: StreamID,
        excluding: StreamID? = nil,
        pageSize: Int = GReaderClient.defaultPageSize,
        maximum: Int = GReaderClient.maxUnreadIDs,
        newerThan: Date? = nil
    ) async throws -> ItemIDList {
        // A caller's arithmetic rather than a server's, and the only unchecked
        // `Int` on this path: the ceiling is applied at the end with
        // `prefix(maximum)`, which traps on a negative length. Nothing in the
        // app passes one today — both call sites pass a constant — but a
        // budget computed from "how many more do we want" is the obvious next
        // caller, and a trap in the first pull of every sync is a crash loop.
        let maximum = max(0, maximum)

        var ids: [String] = []
        var discarded = 0
        var continuation: String?

        // `maximum` is denominated in accepted ids, but the cost is incurred per
        // request: a page whose ids `canonical` all refuse decodes cleanly,
        // contributes nothing, and leaves `ids.count` exactly where it was. Cap
        // the requests as well, so the loop is bounded by something the server
        // can't hold still.
        //
        // **The budget is deliberately loose.** `n=` is a maximum, not a
        // promise, and a server or proxy that hands back short pages is not
        // hostile — it trips neither stall guard below, because every page has a
        // fresh cursor and ids the parser accepts. A cap set at the exact arithmetic (`+ 2`, an 8% tolerance)
        // therefore truncated an honest large sync: measured at 500 ids per
        // page, the pull stopped at 13,500 of 25,000 and reported the ceiling
        // warning, which names the wrong number. Multiplying carries a server
        // filling pages a quarter of the way and still bounds a hostile one at a
        // fixed number of round trips, which is the whole point of the cap.
        var requests = 0
        let maxRequests = maximum / max(1, pageSize) * Self.requestBudgetMultiplier + 2

        while ids.count < maximum, requests < maxRequests {
            requests += 1
            let page = try await itemIDs(
                in: stream,
                excluding: excluding,
                // Never ask for more than the ceiling allows, so the last page
                // can't overshoot and get thrown away.
                limit: min(pageSize, maximum - ids.count),
                continuation: continuation,
                newerThan: newerThan
            )
            let accepted = page.canonicalIDs
            ids.append(contentsOf: accepted)
            discarded += page.itemRefs.count - accepted.count

            // A server that echoes the same continuation forever would otherwise
            // spin here; treat a repeat as the end of the stream.
            guard let next = page.continuation, next != continuation else {
                return ItemIDList(ids: ids, isTruncated: false, discardedIDs: discarded)
            }

            // A page that claims a fresh cursor but yields no id this client can
            // use — none it can parse, or none at all — is not progress:
            // following it buys another request at the same price. Stop, and
            // call the list incomplete: the server still says there's more, so
            // read-by-absence must not run against it. An empty `itemRefs`
            // belongs on this side of the split, not with end-of-stream; a page
            // that says there is more is not a whole stream however few refs it
            // carries.
            guard !accepted.isEmpty else {
                return ItemIDList(ids: ids, isTruncated: true, discardedIDs: discarded)
            }
            continuation = next
        }

        // Fell out at the ceiling — or at the request cap — with a continuation
        // still in hand, so the stream has more. Say so rather than passing off
        // a partial list as complete: the sync engine changes what it does
        // with it.
        return ItemIDList(
            ids: Array(ids.prefix(maximum)),
            isTruncated: true,
            discardedIDs: discarded
        )
    }

    func contents(ids: [String]) async throws -> [ItemDTO] {
        guard !ids.isEmpty else { return [] }

        var items: [ItemDTO] = []
        for batch in stride(from: 0, to: ids.count, by: Self.contentsBatchSize) {
            let slice = ids[batch..<min(batch + Self.contentsBatchSize, ids.count)]
            let data = try await authenticatedData(limit: Self.maxContentsResponseBytes) { _ in
                self.endpoint.post(
                    "stream/items/contents",
                    form: slice.map { ("i", $0) },
                    editToken: nil
                )
            }
            let decoded = try decode(ItemsDTO.self, from: data)
            items.append(contentsOf: decoded.items)
        }
        return items
    }

    // MARK: - Mutations

    func setRead(_ ids: [String], isRead: Bool) async throws {
        guard !ids.isEmpty else { return }

        for batch in stride(from: 0, to: ids.count, by: Self.contentsBatchSize) {
            let slice = ids[batch..<min(batch + Self.contentsBatchSize, ids.count)]
            _ = try await authenticatedData(needsEditToken: true) { token in
                var form: [(String, String)] = slice.map { ("i", $0) }
                form.append((isRead ? "a" : "r", StreamID.read.rawValue))
                return self.endpoint.post("edit-tag", form: form, editToken: token)
            }
        }
    }

    /// Marks a whole stream read up to `date`.
    ///
    /// `ts` is **nanoseconds** here, unlike `newestItemTimestampUsec` elsewhere
    /// in the API. Sending microseconds marks a few decades' worth of nothing.
    ///
    /// `date` has no default on purpose. `.now` would also mark read everything
    /// the server ingested between the user's tap and the request landing —
    /// articles they never saw. Callers pass the newest `crawledAt` in the scope
    /// they were actually looking at; `PendingOperationQueue` is the one that
    /// works it out.
    func markAllAsRead(in stream: StreamID, olderThan date: Date) async throws {
        let nanoseconds = date.epochUnits(perSecond: 1_000_000_000)
        _ = try await authenticatedData(needsEditToken: true) { token in
            self.endpoint.post(
                "mark-all-as-read",
                form: [("s", stream.rawValue), ("ts", String(nanoseconds))],
                editToken: token
            )
        }
    }
}

private extension Date {
    /// The epoch offset scaled by `unitsPerSecond` and rounded **down**,
    /// saturating instead of trapping.
    ///
    /// Down, because both callers pass a bound: rounding a sync lower bound up
    /// skips the items in the fraction of a second it crosses, and rounding a
    /// Mark All Read cutoff up marks articles the user never saw.
    ///
    /// Sync bounds and the Mark All Read cutoff are both derived from
    /// server-supplied timestamps, and `Int64(_:)` traps rather than throwing on
    /// an out-of-range or non-finite value — a crash no `catch` upstream can
    /// contain, and one the durable operation queue would replay on every
    /// launch. `ItemDTO.crawledAt` rejects implausible timestamps on the way in;
    /// this covers rows already stored before it did.
    nonisolated func epochUnits(perSecond unitsPerSecond: Double) -> Int64 {
        let scaled = (timeIntervalSince1970 * unitsPerSecond).rounded(.down)
        guard !scaled.isNaN else { return 0 }
        // 2^63, exactly representable as a `Double` and one past `Int64.max`.
        let overflow = 9_223_372_036_854_775_808.0
        guard scaled < overflow else { return .max }
        guard scaled > -overflow else { return .min }
        return Int64(scaled)
    }
}

/// Notes whether a task was redirected, for the sake of the error message, and
/// refuses a hop its rule doesn't allow (#135).
///
/// CFNetwork strips `Authorization` on every redirect — cross-host *and*
/// same-host, verified dynamically — which is why a sync token cannot leak that
/// way, and also why a FreshRSS that 302s inside itself (a trailing slash, a
/// moved path, a canonical host) hard-fails: the redirected request arrives
/// unauthenticated, the 401 clears both tokens, and the retry arrives
/// unauthenticated too. What the user saw was `unauthorized`, which blames
/// their credentials for the server's configuration.
///
/// **Deliberately does not re-attach the header.** Putting credentials back on
/// a hop is exactly what CFNetwork strips them to prevent, and getting the
/// match wrong — a host suffix rather than an exact host, a scheme downgrade —
/// hands the sync token to whoever controls the redirect. The address the user
/// typed is the thing to fix, and this makes the app say so.
///
/// **One instance per request**, like `PublicHostRedirectPolicy`: the hop it
/// records is that request's.
nonisolated final class RedirectRecorder: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let lock = NSLock()
    private var target: String?
    private var refusal: String?
    private let allows: @Sendable (URL) -> Bool

    init(allows: @escaping @Sendable (URL) -> Bool) {
        self.allows = allows
    }

    /// The host of a hop that was refused, or nil when none was.
    var refused: String? {
        lock.withLock { refusal }
    }

    /// The host of the first hop, or nil when there was none. Written on
    /// `URLSession`'s delegate queue and read after `data(for:delegate:)` has
    /// returned; the lock is what makes that ordering safe to rely on rather
    /// than true by luck.
    var redirectedTo: String? {
        lock.withLock { target }
    }

    /// The completion-handler spelling for the reason `PublicHostRedirectPolicy`
    /// gives: Swift 6.3.3 crashes in SILGen emitting the Objective-C thunk for
    /// the `async` form.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // origin-rule: only names the host in the error message.
        let host = request.url?.host() ?? request.url?.absoluteString ?? ""
        let isAllowed = request.url.map(allows) ?? false
        lock.withLock {
            if !isAllowed { refusal = host }
            // The first hop is the one that dropped the header. A later one
            // only says where an already-doomed request wandered to.
            if target == nil {
                target = host
            }
        }
        completionHandler(isAllowed ? request : nil)
    }
}
