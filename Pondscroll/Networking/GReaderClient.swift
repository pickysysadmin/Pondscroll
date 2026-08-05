//
//  GReaderClient.swift
//  Pondscroll
//

import Foundation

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
    func unreadCounts() async throws -> UnreadCountsDTO

    /// One page of item ids. `nil` continuation means the first page.
    func itemIDs(
        in stream: StreamID,
        excluding: StreamID?,
        limit: Int,
        continuation: String?
    ) async throws -> ItemIDsDTO

    /// Every id in a stream, following continuations to exhaustion.
    func allItemIDs(in stream: StreamID, excluding: StreamID?, pageSize: Int) async throws -> [String]

    /// Article bodies. Ids may be in either form; batching is handled internally.
    func contents(ids: [String]) async throws -> [ItemDTO]

    func setRead(_ ids: [String], isRead: Bool) async throws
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

    private let endpoint: GReaderEndpoint
    private let credentials: GReaderCredentials
    private let session: URLSession

    /// `Auth=` from `ClientLogin`. Long-lived; only invalidated by a 401.
    private var authToken: String?

    /// The `T=` value every mutation must carry. Short-lived by design.
    private var editToken: String?

    /// In-flight login, so concurrent first calls share one round trip.
    private var loginTask: Task<String, Error>?

    init(credentials: GReaderCredentials, session: URLSession = .shared) throws {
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
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        guard (200..<300).contains(status) else {
            // 401/403 here means bad credentials, not an expired session.
            throw status == 401 || status == 403
                ? GReaderError.authenticationFailed
                : GReaderError.httpFailure(status: status)
        }
        guard let token = Self.parseAuthToken(from: data) else {
            throw GReaderError.authenticationFailed
        }
        return token
    }

    /// `ClientLogin` answers with `SID=…`, `LSID=…`, `Auth=…` on separate lines.
    /// Only the last one matters.
    static func parseAuthToken(from data: Data) -> String? {
        guard let body = String(data: data, encoding: .utf8) else { return nil }
        for line in body.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("Auth=") else { continue }
            let token = line.dropFirst("Auth=".count).trimmingCharacters(in: .whitespaces)
            return token.isEmpty ? nil : token
        }
        return nil
    }

    private func currentEditToken() async throws -> String {
        if let editToken { return editToken }
        let data = try await authenticatedData { _ in self.endpoint.get("token", json: false) }
        let token = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GReaderError.missingEditToken }
        editToken = token
        return token
    }

    // MARK: - Transport

    /// Runs a request with the auth header attached, refreshing both tokens and
    /// retrying exactly once on a 401.
    ///
    /// The request is rebuilt on retry rather than reused, because a mutation's
    /// `T=` lives in the body and a stale one is precisely what caused the 401.
    private func authenticatedData(
        needsEditToken: Bool = false,
        build: (String?) throws -> URLRequest
    ) async throws -> Data {
        var hasRetried = false

        while true {
            let auth = try await currentAuthToken()
            let edit = needsEditToken ? try await currentEditToken() : nil

            var request = try build(edit)
            request.setValue("GoogleLogin auth=\(auth)", forHTTPHeaderField: "Authorization")

            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0

            if status == 401 {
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

    func unreadCounts() async throws -> UnreadCountsDTO {
        let data = try await authenticatedData { _ in self.endpoint.get("unread-count") }
        return try decode(UnreadCountsDTO.self, from: data)
    }

    func itemIDs(
        in stream: StreamID,
        excluding: StreamID? = nil,
        limit: Int = GReaderClient.defaultPageSize,
        continuation: String? = nil
    ) async throws -> ItemIDsDTO {
        let data = try await authenticatedData { _ in
            var query: [(String, String)] = [
                ("s", stream.rawValue),
                ("n", String(limit)),
            ]
            if let excluding { query.append(("xt", excluding.rawValue)) }
            if let continuation { query.append(("c", continuation)) }
            return self.endpoint.get("stream/items/ids", query: query)
        }
        return try decode(ItemIDsDTO.self, from: data)
    }

    func allItemIDs(
        in stream: StreamID,
        excluding: StreamID? = nil,
        pageSize: Int = GReaderClient.defaultPageSize
    ) async throws -> [String] {
        var ids: [String] = []
        var continuation: String?

        repeat {
            let page = try await itemIDs(
                in: stream,
                excluding: excluding,
                limit: pageSize,
                continuation: continuation
            )
            ids.append(contentsOf: page.canonicalIDs)

            // A server that echoes the same continuation forever would otherwise
            // spin here; treat a repeat as the end of the stream.
            guard let next = page.continuation, next != continuation, !page.itemRefs.isEmpty else {
                break
            }
            continuation = next
        } while true

        return ids
    }

    func contents(ids: [String]) async throws -> [ItemDTO] {
        guard !ids.isEmpty else { return [] }

        var items: [ItemDTO] = []
        for batch in stride(from: 0, to: ids.count, by: Self.contentsBatchSize) {
            let slice = ids[batch..<min(batch + Self.contentsBatchSize, ids.count)]
            let data = try await authenticatedData { _ in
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
    func markAllAsRead(in stream: StreamID, olderThan date: Date = .now) async throws {
        let nanoseconds = Int64((date.timeIntervalSince1970 * 1_000_000_000).rounded())
        _ = try await authenticatedData(needsEditToken: true) { token in
            self.endpoint.post(
                "mark-all-as-read",
                form: [("s", stream.rawValue), ("ts", String(nanoseconds))],
                editToken: token
            )
        }
    }
}
