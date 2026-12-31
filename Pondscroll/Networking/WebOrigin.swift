//
//  WebOrigin.swift
//  Pondscroll
//

import Foundation

/// The scheme, host and port a web address goes to, all three known (#135).
/// Copied from Pondping, without the parts that draw an address.
///
/// **Why a type.** `URL`'s parts are nil both when they're absent and when they
/// can't be read. `URL.port` is nil for `:99999999999999999999`, which reads as
/// 443, while URLSession connects to port 65535. Here a part that can't be read
/// means no origin.
///
/// This file is the only one that decides whether two addresses are the same
/// place (`scripts/check-origin-rules.sh`).
///
/// **Not `Equatable`, on purpose.** An unreadable address has no origin, and
/// `WebOrigin(a) == WebOrigin(b)` would call two of those the same, because nil
/// equals nil. `isSame(as:)` can't.
nonisolated struct WebOrigin: Sendable {

    enum Scheme: String, Sendable {
        case http, https

        var defaultPort: Int { self == .https ? 443 : 80 }
    }

    let scheme: Scheme
    /// In lowercase, an international name as `xn--…`, an IPv6 address in its
    /// brackets, and without a rooted name's trailing dot.
    let host: String
    /// The scheme's own when the address gives none.
    let port: Int

    /// The most a DNS name can have.
    static let maxHostLength = 253

    /// Nil unless each part is clear: `http` or `https`; a host with no empty
    /// label and no escape; and a port, if there's text for one, from 1 to
    /// 65535. URLSession wraps a larger one, so `:80000` goes to 14464.
    ///
    /// User info, the path and the rest aren't part of an origin, so they
    /// don't matter here.
    init?(_ address: String) {
        guard let components = URLComponents(string: address),
              let scheme = components.scheme.flatMap({ Scheme(rawValue: $0.lowercased()) }),
              // `encodedHost`, not `percentEncodedHost`, which escapes every
              // international name, even one written as `xn--…`.
              var host = components.encodedHost?.lowercased() else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        guard Self.isClear(host) else { return nil }
        if let text = components.portText {
            // The length too: `:0…0443` can be as long as the address.
            guard text.utf8.count <= 5, let port = Int(text), (1...65535).contains(port) else { return nil }
            self.port = port
        } else {
            // `https://host:` as well. RFC 3986 calls that the default port,
            // and it's where URLSession goes.
            port = scheme.defaultPort
        }
        self.scheme = scheme
        self.host = host
    }

    init?(_ url: URL) {
        self.init(url.absoluteString)
    }

    /// The longest an IPv6 address can be written, ending in an IPv4 one:
    /// `0000:0000:0000:0000:0000:ffff:255.255.255.255`.
    private static let maxIPv6Length = 45
    /// The longest name a network interface can have (`IFNAMSIZ`, less its NUL).
    private static let maxZoneLength = 15

    /// An escape would give one host two spellings. Only the `%25` before a
    /// link-local IPv6 address's zone (`[fe80::1%25en0]`) may stay.
    private static func isClear(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= maxHostLength, host.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        guard host.hasPrefix("[") else {
            return !host.contains("%") && !host.split(separator: ".", omittingEmptySubsequences: false).contains("")
        }
        return isClearIPv6(host)
    }

    /// Whether a host in brackets is an IPv6 address, with a zone only where
    /// one means something: on a link-local address, and no longer than an
    /// interface name. The address is parsed, because Foundation takes anything
    /// in the brackets.
    private static func isClearIPv6(_ host: String) -> Bool {
        guard host.hasSuffix("]") else { return false }
        var address = host.dropFirst().dropLast()
        var zone: Substring?
        if let mark = address.range(of: "%25") {
            zone = address[mark.upperBound...]
            address = address[..<mark.lowerBound]
        }
        // `inet_pton` would read a zone itself, and takes any number of zeros
        // before a group, so the length is checked too.
        var parsed = in6_addr()
        guard !address.contains("%"), address.utf8.count <= maxIPv6Length,
              inet_pton(AF_INET6, String(address), &parsed) == 1 else { return false }
        guard let zone else { return true }
        // fe80::/10, however it's spelled.
        let isLinkLocal = withUnsafeBytes(of: parsed) { $0[0] == 0xFE && $0[1] & 0xC0 == 0x80 }
        return isLinkLocal && (1...maxZoneLength).contains(zone.utf8.count) && zone.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A)  // 0-9, a-z
                || byte == 0x2D || byte == 0x2E || byte == 0x5F                // - . _
        }
    }

    // MARK: - Comparing

    /// False for nil, an address that couldn't be read.
    func isSame(as other: WebOrigin?) -> Bool {
        guard let other else { return false }
        return scheme == other.scheme && host == other.host && port == other.port
    }

    /// The host, with the port when it isn't the scheme's own.
    var authority: String { port == scheme.defaultPort ? host : "\(host):\(port)" }
}

nonisolated private extension URLComponents {
    /// The port as written, or nil without one. `port` is nil as well when the
    /// number is too large for an `Int`.
    var portText: String? {
        guard let string, let range = rangeOfPort else { return nil }
        return String(string[range])
    }
}
