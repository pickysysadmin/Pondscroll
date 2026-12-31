//
//  PrivateNetworkGuard.swift
//  Pondscroll
//

import Foundation

/// Keeps a fetch that begins at a feed-supplied URL from reaching this device or
/// the network around it.
///
/// An article's link arrives from the feed and is decoded without any host or
/// scheme restriction, so the only thing standing between a hostile publisher
/// and the reader's LAN is what this checks. The `https` gate alone is not it:
/// the gate is applied to the URL the feed gave, and a server is free to answer
/// that request with `302 Location: http://192.168.1.1/setup.cgi?…`, which
/// `URLSession` follows by default because nothing in the app installs a
/// redirect policy.
///
/// **App Transport Security does not cover this.** ATS refuses cleartext to a
/// public host but carves out loopback, RFC 1918 and link-local addresses
/// precisely so local-device apps work — which is the exact set an attacker
/// wants. Verified against a probe bundle built from this project's own
/// generated `Info.plist`: `http://example.com/` failed with `-1022`, while
/// `http://192.168.0.1/` connected, and a full `https → http://127.0.0.1`
/// redirect chain was followed to completion.
///
/// The reachable damage is small — the request is blind, the response never
/// returns to whoever caused it, and it takes one tap — but the fix is cheap and
/// the alternative is trusting an arbitrary publisher with the shape of the
/// user's home network.
nonisolated enum PrivateNetworkGuard {

    /// Throws unless `url` is `https` and names a host that is not, on its face,
    /// a private or local address.
    ///
    /// Synchronous and literal-only: it answers from the URL's own text. Use
    /// ``validate(_:)`` on any path that can afford to wait, since a name that
    /// *resolves* to `127.0.0.1` looks perfectly ordinary here.
    static func validateWithoutResolving(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https" else {
            throw ExtractionError.insecureArticleLink(url.scheme ?? "")
        }
        // origin-rule: asks whether the host is private, not whether two match.
        guard let host = url.host(percentEncoded: false), !host.isEmpty else {
            throw ExtractionError.privateAddress("")
        }
        guard !isBlocked(host: host) else {
            throw ExtractionError.privateAddress(host)
        }
    }

    /// ``validateWithoutResolving(_:)`` plus a name lookup, so a public-looking
    /// name that answers with a private address is refused too.
    ///
    /// This does not close DNS rebinding — the name is resolved once here and
    /// again by `URLSession`, and an authoritative server that answers
    /// differently the second time wins the race. It does close the far more
    /// accessible version of the same attack, where a host simply publishes an
    /// `A` record pointing at `127.0.0.1`, and it catches the legacy numeric
    /// forms (`http://127.1/`, `http://2130706433/`) that the literal check is
    /// deliberately strict about.
    ///
    /// **Blocking**, because `getaddrinfo` is. Call it from a thread that can
    /// afford to wait — ``validate(_:)`` is the version that gets that right.
    static func validateBlocking(_ url: URL) throws {
        try validateWithoutResolving(url)
        // origin-rule: the name to look up.
        guard let host = url.host(percentEncoded: false) else { return }

        // Resolution *failing* is not evidence of anything. A proxied client
        // never resolves names itself, so a lookup that errors here would still
        // have been fetched perfectly well by `URLSession` — treating that as a
        // block would break those users to no security end. Only an answer that
        // arrives and is private counts against the URL.
        for bytes in resolve(host) where isBlocked(addressBytes: bytes) {
            throw ExtractionError.privateAddress(host)
        }
    }

    /// ``validateBlocking(_:)`` moved off the calling actor.
    static func validate(_ url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try validateBlocking(url)
        }.value
    }

    /// Whether `url` may be fetched, as a `Bool` — for the redirect delegate,
    /// which has no way to throw.
    static func allows(_ url: URL) -> Bool {
        do {
            try validateBlocking(url)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Hosts

    /// Names as well as addresses: an unqualified name is whatever the local
    /// resolver decides it is, and mDNS makes `.local` mean "someone on this
    /// network" by definition.
    static func isBlocked(host: String) -> Bool {
        // A URL's IPv6 literal is bracketed on the wire, and whether those
        // brackets survive into `host()` has varied, so both forms are handled.
        var name = host.lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") {
            name = String(name.dropFirst().dropLast())
        }
        // A zone index (`fe80::1%en0`) is not part of the address.
        if let percent = name.firstIndex(of: "%") {
            name = String(name[name.startIndex..<percent])
        }
        if name.isEmpty { return true }

        if let bytes = addressBytes(of: name) {
            return isBlocked(addressBytes: bytes)
        }

        // A trailing dot is a rooted FQDN, not a label.
        let trimmed = name.hasSuffix(".") ? String(name.dropLast()) : name
        if !trimmed.contains(".") { return true }
        return Self.localSuffixes.contains { trimmed.hasSuffix($0) }
    }

    private static let localSuffixes = [".local", ".localhost", ".internal", ".home.arpa"]

    // MARK: - Addresses

    /// The address as raw network-order bytes — 4 for IPv4, 16 for IPv6 — or
    /// `nil` when the string is a name rather than an address.
    ///
    /// `inet_aton` rather than `inet_pton` for IPv4 on purpose: it accepts the
    /// legacy forms (`127.1`, `2130706433`, `0x7f.0.0.1`) that `getaddrinfo`
    /// also accepts and that a strict dotted-quad parser would wave through as
    /// a hostname.
    private static func addressBytes(of host: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_aton(host, &v4) == 1 {
            return withUnsafeBytes(of: v4.s_addr) { Array($0) }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            return withUnsafeBytes(of: v6) { Array($0) }
        }
        return nil
    }

    static func isBlocked(addressBytes bytes: [UInt8]) -> Bool {
        switch bytes.count {
        case 4: isBlockedIPv4(bytes)
        case 16: isBlockedIPv6(bytes)
        // Neither family. Nothing legitimate produces this, so it is refused
        // rather than guessed at.
        default: true
        }
    }

    private static func isBlockedIPv4(_ bytes: [UInt8]) -> Bool {
        switch (bytes[0], bytes[1]) {
        case (0, _): true                          // 0.0.0.0/8, "this network"
        case (10, _): true                         // RFC 1918
        case (100, 64...127): true                 // 100.64.0.0/10, CGNAT
        case (127, _): true                        // loopback
        case (169, 254): true                      // 169.254.0.0/16, link-local
        case (172, 16...31): true                  // RFC 1918
        case (192, 0) where bytes[2] == 0: true    // 192.0.0.0/24, protocol assignments
        case (192, 168): true                      // RFC 1918
        case (198, 18...19): true                  // 198.18.0.0/15, benchmarking
        case (224...255, _): true                  // multicast, reserved, broadcast
        default: false
        }
    }

    private static func isBlockedIPv6(_ bytes: [UInt8]) -> Bool {
        // ::ffff:a.b.c.d and the deprecated ::a.b.c.d both reach an IPv4
        // destination, so the IPv4 rules are what actually apply to them.
        let leadingZeros = bytes.prefix(10).allSatisfy { $0 == 0 }
        if leadingZeros, bytes[10] == 0xff, bytes[11] == 0xff {
            return isBlockedIPv4(Array(bytes[12...]))
        }
        if leadingZeros, bytes[10] == 0, bytes[11] == 0 {
            // Covers `::` and `::1` as well as `::a.b.c.d`; every one of them
            // is either unspecified, loopback, or an IPv4 destination.
            return true
        }
        // 64:ff9b::/96 and 64:ff9b:1::/48, NAT64 — the embedded IPv4 address is
        // the machine that ends up being reached.
        if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xff, bytes[3] == 0x9b {
            return true
        }
        if bytes[0] & 0xfe == 0xfc { return true }              // fc00::/7, unique-local
        if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { return true }  // fe80::/10, link-local
        if bytes[0] == 0xff { return true }                     // ff00::/8, multicast
        return false
    }

    // MARK: - Resolution

    /// Every address the name currently answers with, as raw bytes.
    ///
    /// An empty array means "no answer", which ``validateBlocking(_:)``
    /// deliberately treats as permission rather than refusal.
    private static func resolve(_ host: String) -> [[UInt8]] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &head) == 0, let head else { return [] }
        defer { freeaddrinfo(head) }

        var addresses: [[UInt8]] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ai_next }
            guard let socketAddress = entry.pointee.ai_addr else { continue }
            switch Int32(socketAddress.pointee.sa_family) {
            case AF_INET:
                socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    addresses.append(withUnsafeBytes(of: $0.pointee.sin_addr.s_addr) { Array($0) })
                }
            case AF_INET6:
                socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    addresses.append(withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) })
                }
            default:
                break
            }
        }
        return addresses
    }
}

// MARK: - Redirect policy

/// Re-applies ``PrivateNetworkGuard`` to every hop of a redirect chain.
///
/// Attached per task via `URLSession.data(for:delegate:)` rather than to a
/// session, so it costs nothing on the paths that don't want it and the shared
/// session stays shared.
///
/// **Refusing a hop is not an error at this layer.** Returning `nil` tells
/// `URLSession` to stop and hand back the redirect response itself, body and
/// all — so the caller sees a `3xx` where it expected a `2xx`. Since a redirect
/// that *was* allowed is followed and never surfaces, any `3xx` reaching the
/// caller means this refused it, which is what
/// ``ExtractionError/blockedRedirect(_:)`` is for.
///
/// **One instance per fetch**, because ``refusedHost`` is about that fetch. A
/// delegate method cannot throw, so the host it turned down is left here for
/// the caller to pick up and put in the message the reader shows — otherwise
/// all the user learns is that *something* was blocked, which is no help in
/// telling a real attack from their own NAS.
nonisolated final class PublicHostRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let lock = NSLock()
    private var refused: String?

    /// The host of the first hop this refused, or `nil` if it refused none.
    ///
    /// Written on `URLSession`'s delegate queue and read by the caller once
    /// `data(for:delegate:)` has returned, which orders the two — the lock is
    /// what makes that safe to say rather than merely true in practice.
    var refusedHost: String? {
        lock.withLock { refused }
    }

    /// **The completion-handler spelling, not the `async` one.** Swift imports
    /// this selector as an `async` method too, and that form reads better — but
    /// Swift 6.3.3 crashes in SILGen emitting the Objective-C thunk for it
    /// (`emitNativeToForeignThunk`, `emitManagedLoadCopy`), so the whole target
    /// fails to compile. This spelling is also the one that cannot silently not
    /// be called, which the `WKNavigationDelegate` work in Chunk 6 learned to
    /// care about.
    ///
    /// The check blocks on `getaddrinfo`. That is deliberate: this runs on
    /// `URLSession`'s own delegate queue rather than the main thread, redirects
    /// are rare, and a synchronous answer avoids handing an escaping
    /// non-`Sendable` completion handler to a task.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, PrivateNetworkGuard.allows(url) else {
            // The first refusal is the one worth reporting: it is the hop the
            // chain actually died on, and a later one would only describe
            // wherever a retry wandered to next.
            lock.withLock {
                // origin-rule: only names the host in the error message.
                if refused == nil { refused = request.url?.host() ?? "" }
            }
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
