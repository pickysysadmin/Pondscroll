//
//  StubURLProtocol.swift
//  PondscrollTests
//

import Foundation

/// A canned HTTP exchange returned by the stub.
nonisolated struct StubExchange: Sendable {
    var status: Int = 200
    var body: Data = Data()
    var headers: [String: String] = [:]
    /// Where this exchange redirects to, if it does. `URLSession` does not
    /// follow a `Location` header a `URLProtocol` merely returns — the protocol
    /// has to announce the redirect itself — so this is what drives the
    /// session's redirect handling, and with it any task delegate's
    /// `willPerformHTTPRedirection`.
    var redirect: URL?

    static func ok(_ body: Data) -> StubExchange { StubExchange(status: 200, body: body) }
    static func ok(_ text: String) -> StubExchange { .ok(Data(text.utf8)) }
    static func status(_ code: Int, _ text: String = "") -> StubExchange {
        StubExchange(status: code, body: Data(text.utf8))
    }
    static func redirect(to target: URL, status: Int = 302) -> StubExchange {
        StubExchange(
            status: status,
            headers: ["Location": target.absoluteString],
            redirect: target
        )
    }
}

/// A request as the stub saw it, with the body already drained.
nonisolated struct RecordedRequest: Sendable {
    let url: URL
    let method: String
    let headers: [String: String]
    let body: Data?

    var query: String? { URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery }
    var path: String { url.path }
    var bodyString: String { body.map { String(decoding: $0, as: UTF8.self) } ?? "" }
    var authorization: String? { headers["Authorization"] }

    /// Form pairs from the body, still percent-encoded — assertions about
    /// escaping need to see the wire form, not a decoded copy of it.
    var bodyPairs: [(String, String)] {
        bodyString.split(separator: "&").compactMap { pair in
            let halves = pair.split(separator: "=", maxSplits: 1)
            guard halves.count == 2 else { return nil }
            return (String(halves[0]), String(halves[1]))
        }
    }
}

/// Intercepts every request made through a session configured with it, so the
/// client can be driven end to end without a server.
///
/// The state is static because `URLProtocol` instances are created by
/// `URLSession`, leaving no way to inject anything. Suites using it are marked
/// `.serialized` so the shared state isn't raced.
nonisolated final class StubURLProtocol: URLProtocol, @unchecked Sendable {

    typealias Handler = @Sendable (RecordedRequest) -> StubExchange

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var recorded: [RecordedRequest] = []

    /// A session that routes everything through this stub.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func install(_ handler: @escaping Handler) {
        lock.withLock {
            self.handler = handler
            recorded = []
        }
    }

    /// Serves the given exchanges in order, repeating the last one once exhausted.
    static func installSequence(_ exchanges: [StubExchange]) {
        let counter = Counter()
        install { _ in
            let index = counter.next()
            return exchanges[min(index, exchanges.count - 1)]
        }
    }

    static func reset() {
        lock.withLock {
            handler = nil
            recorded = []
        }
    }

    static var requests: [RecordedRequest] {
        lock.withLock { recorded }
    }

    // MARK: URLProtocol

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let recordedRequest = RecordedRequest(
            url: request.url!,
            method: request.httpMethod ?? "GET",
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.drainedBody
        )

        let exchange = Self.lock.withLock { () -> StubExchange in
            Self.recorded.append(recordedRequest)
            return Self.handler?(recordedRequest) ?? .status(500, "no handler installed")
        }

        let response = HTTPURLResponse(
            url: recordedRequest.url,
            statusCode: exchange.status,
            httpVersion: "HTTP/1.1",
            headerFields: exchange.headers
        )!
        // A redirect is announced rather than returned: `URLSession` does not act
        // on a `Location` header a protocol merely hands back. The session then
        // asks its task delegate whether to follow it — which is the branch
        // `PublicHostRedirectPolicy` exists to take.
        //
        // The response is delivered afterwards either way, and that is not
        // belt-and-braces. A delegate that *refuses* the hop leaves the session
        // needing something to complete the task with, and a protocol that
        // announced a redirect and then said nothing more hangs until the
        // request times out. When the hop is allowed instead, the session has
        // already torn this load down and the extra callbacks go nowhere.
        if let target = exchange.redirect {
            var followUp = URLRequest(url: target)
            followUp.httpMethod = "GET"
            client?.urlProtocol(self, wasRedirectedTo: followUp, redirectResponse: response)
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: exchange.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// Thread-safe call counter for `installSequence`.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.withLock {
                defer { value += 1 }
                return value
            }
        }
    }
}

private extension URLRequest {
    /// `URLSession` moves a POST body onto `httpBodyStream` before the protocol
    /// sees it, so `httpBody` is nil here even when one was set.
    nonisolated var drainedBody: Data? {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return nil }

        stream.open()
        defer { stream.close() }

        var data = Data()
        let capacity = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }

        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: capacity)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// A call counter a `@Sendable` stub handler can close over.
///
/// The handler runs on a `URLSession` loader thread and the test asserts on the
/// main one, so "how many times was this asked" needs a lock around it. Shared
/// rather than per-suite: every test that stubs a paging server needs exactly
/// this, and two copies of it drift.
nonisolated final class LockedCounter: @unchecked Sendable {

    private let lock = NSLock()
    private var value = 0

    /// The current count, then one more. Zero-based, so the first caller sees 0.
    func next() -> Int {
        lock.withLock {
            defer { value += 1 }
            return value
        }
    }

    /// What `next` would return, without advancing it.
    var count: Int { lock.withLock { value } }
}
