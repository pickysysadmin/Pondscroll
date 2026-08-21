//
//  FaviconLoader.swift
//  Pondscroll
//

import Foundation

/// Downloads feed favicons and caches the bytes through `FeedStore`.
///
/// `subscription/list` only ever hands over a URL, so `Feed.iconData` stays nil
/// until something fetches it. This is that something. It runs off the sync
/// path deliberately — a favicon that fails to download must not fail a sync,
/// and the sidebar renders perfectly well with the fallback glyph.
///
/// Not part of `GReaderClient`: these are ordinary image requests carrying no
/// credentials. They do go to the same host, though, and only that host — see
/// `fetch(_:from:)` for why an icon URL is not allowed to name anywhere else.
actor FaviconLoader {

    /// Anything larger isn't a favicon. A cap matters because the bytes go into
    /// the same store the article cache lives in.
    static let maxBytes = 512 * 1024

    private let feeds: any FeedStore
    private let session: URLSession

    /// Feeds with a download in progress. Without it, two overlapping refreshes
    /// would each queue a request for every uncached icon.
    private var inFlight: Set<String> = []

    /// Feeds whose download already failed this launch. A feed whose icon URL
    /// 404s would otherwise be retried on every single refresh, forever — the
    /// store can't remember the failure, because "no bytes" is also the state of
    /// an icon nobody has tried yet.
    private var failed: Set<String> = []

    init(feeds: any FeedStore, session: URLSession = .shared) {
        self.feeds = feeds
        self.session = session
    }

    /// Downloads icons for every feed that has a URL but no cached bytes.
    ///
    /// Returns true when at least one icon was written, which is the caller's
    /// cue to reload the sidebar — and only then, so a refresh that fetched
    /// nothing doesn't churn the tree.
    ///
    /// Sequential rather than concurrent. Each icon is downloaded once for the
    /// lifetime of its URL, so this is a one-off cost on a fresh install; the
    /// store already drops the cached bytes by itself whenever the URL moves.
    ///
    /// `authority` is the configured sync server's host and port — build it with
    /// `FaviconLoader.authority(of:)` — and it is the **only** origin this will
    /// fetch from. Passing nil — no account — fetches nothing.
    ///
    /// It is a parameter rather than actor state because it belongs to whichever
    /// account is signed in *now*: state here would have to be kept in step with
    /// sign-in, sign-out and a Keychain restore at launch, and the caller
    /// already knows the answer at the moment it asks.
    @discardableResult
    func fetchMissing(for snapshots: [FeedSnapshot], from authority: String?) async -> Bool {
        guard let authority, !authority.isEmpty else { return false }
        var didWrite = false
        for snapshot in snapshots where needsFetch(snapshot) {
            if await fetch(snapshot, from: authority) { didWrite = true }
        }
        return didWrite
    }

    /// Forgets the failure list, so a feed whose icon host was down gets another
    /// go. Called on an explicit user-initiated refresh, not on an automatic one.
    func retryFailures() {
        failed.removeAll()
    }

    /// Forgets both lists, for an account that has just been removed.
    ///
    /// The in-flight set goes too: its ids belong to feeds that no longer exist,
    /// and keeping them would block the new account's feeds if the ids collided.
    /// A download still running writes to a row that has been deleted, which the
    /// store treats as a no-op.
    func forgetEverything() {
        failed.removeAll()
        inFlight.removeAll()
    }

    private func needsFetch(_ snapshot: FeedSnapshot) -> Bool {
        snapshot.iconData == nil
            && snapshot.iconURL != nil
            && !inFlight.contains(snapshot.id)
            && !failed.contains(snapshot.id)
    }

    private func fetch(_ snapshot: FeedSnapshot, from authority: String) async -> Bool {
        guard let url = snapshot.iconURL else { return false }
        // Same transport rule as the API: https only, no exceptions. A feed
        // advertising an http icon simply gets the fallback glyph.
        //
        // And the same host as the API, which is the rule that matters. FreshRSS
        // proxies every icon through its own `f.php?h=…`, so on a normal install
        // this changes nothing — but `iconUrl` is a field the *server* fills in,
        // and the Google Reader protocol does not say it has to point at the
        // server. A server that passes the publisher's declared favicon URL
        // straight through is handing this loader an arbitrary host, fetched
        // automatically on sync with nobody choosing it.
        //
        // Restricting to the configured host removes that outright rather than
        // filtering it: there is no address classification to get subtly wrong,
        // and no name resolution on the sync path. The cost is that a server
        // which serves icons from a separate CDN host gets the fallback glyph —
        // the same thing a feed with no icon already gets, and a decoration
        // rather than an article.
        guard Self.matches(authority: authority, url: url) else {
            failed.insert(snapshot.id)
            return false
        }

        inFlight.insert(snapshot.id)
        defer { inFlight.remove(snapshot.id) }

        do {
            // The check above vetted one URL. A redirect is how a host answers
            // with somewhere else entirely, so the same rule is re-applied to
            // every hop — otherwise `f.php` answering
            // `302 Location: http://192.168.1.1/` walks straight back through.
            let redirectPolicy = SameHostRedirectPolicy(authority: authority)
            let (bytes, response) = try await session.bytes(
                for: URLRequest(url: url),
                delegate: redirectPolicy
            )
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // A declared length over the cap is refused before any of the body
            // is read. Only a hint: a server may lie, and an unknown length is
            // `-1`, which passes here — `collect` is what enforces the cap.
            guard (200..<300).contains(status),
                  response.expectedContentLength <= Int64(Self.maxBytes) else {
                failed.insert(snapshot.id)
                return false
            }
            guard let data = try await collect(bytes) else {
                failed.insert(snapshot.id)
                return false
            }
            try await feeds.setIconData(data, feedID: snapshot.id)
            return true
        } catch {
            failed.insert(snapshot.id)
            return false
        }
    }

    /// Reads the body, or nil if it isn't an icon this will cache.
    ///
    /// `session.data(from:)` was the obvious spelling and the wrong one: it
    /// buffers the whole body and *then* the caller compares against the cap,
    /// so a 200 MiB answer to a favicon request is fully resident in memory
    /// before anything rejects it. The cap has to be applied while reading, not
    /// after. The actor holds one download at a time, so this is the only
    /// buffer live.
    ///
    /// The signature check runs as soon as four bytes exist rather than at the
    /// end. Four is the longest signature `looksLikeImage` knows, so a prefix
    /// that fails then fails on the complete body too — the same verdict, taken
    /// after four bytes instead of after however many the server chooses to
    /// send. That is the common case rather than an exotic one: an HTML error
    /// page returned with a 200 is what the sniff exists to catch.
    private func collect(_ bytes: URLSession.AsyncBytes) async throws -> Data? {
        // `[UInt8]` rather than `Data`: appending a byte at a time is the
        // access pattern here, and the array's amortised growth is cheaper.
        var buffer: [UInt8] = []
        var sniffed = false

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count > Self.maxBytes { return nil }
            if !sniffed, buffer.count >= Self.longestSignature {
                guard Self.looksLikeImage(Data(buffer)) else { return nil }
                sniffed = true
            }
        }

        // A body shorter than the longest signature never reached the check
        // above — a two-byte BMP header is a real, if useless, image.
        let data = Data(buffer)
        return Self.looksLikeImage(data) ? data : nil
    }

    // MARK: - Sniffing

    /// The raster signatures worth recognising.
    ///
    /// SVG is deliberately absent. Neither `UIImage` nor `NSImage` decodes it,
    /// so accepting one would cache bytes that can never render.
    private static let signatures: [[UInt8]] = [
        [0x89, 0x50, 0x4E, 0x47],  // PNG
        [0xFF, 0xD8, 0xFF],        // JPEG
        [0x47, 0x49, 0x46, 0x38],  // GIF8
        [0x00, 0x00, 0x01, 0x00],  // ICO
        [0x42, 0x4D],              // BMP
        [0x52, 0x49, 0x46, 0x46],  // RIFF, i.e. WebP
    ]

    /// How many bytes `collect` has to hold before a failed sniff is final.
    /// Derived rather than written down, so adding a longer signature can't
    /// leave the early check reading too few bytes to recognise it.
    private static let longestSignature = signatures.map(\.count).max() ?? 0

    /// Whether the bytes start with a known raster image signature.
    ///
    /// Cheap, but not decoration: a server that answers a favicon request with
    /// an HTML error page still returns 200, and caching that body would leave
    /// the feed permanently iconless *and* permanently considered fetched —
    /// `iconData != nil` is the only "already downloaded" signal there is.
    nonisolated static func looksLikeImage(_ data: Data) -> Bool {
        signatures.contains { signature in
            data.count >= signature.count
                && Array(data.prefix(signature.count)) == signature
        }
    }
}

// MARK: - Host rule

extension FaviconLoader {

    /// Whether `url` is an `https` URL on exactly `host`.
    ///
    /// Case-insensitive, because a host is, and tolerant of the trailing dot a
    /// rooted FQDN carries — `rss.example.` and `rss.example` are the same name,
    /// and treating them as different would refuse a URL that is perfectly
    /// ordinary rather than hostile.
    ///
    /// Deliberately an exact match rather than a suffix one. Accepting
    /// subdomains would mean `evil.rss.example` passes, and the whole point is
    /// that only the host the user typed into Settings is trusted.
    /// **The port is part of the comparison, not just the name.** `authority` is
    /// the configured server's host and, where it names one, its port. Comparing
    /// names alone let `https://rss.example.com:8443/` pass for a server
    /// configured as `https://rss.example.com/`, which turns a redirect into a
    /// way to reach any TCP port on that machine. Only the semi-trusted server
    /// can emit one, and it is a machine the user already hands their
    /// credentials to — so this is the rule being applied where the code already
    /// claims to apply it, rather than a hole being closed.
    ///
    /// Both sides default to 443 when no port is written, so a server on the
    /// standard port and an icon URL that spells `:443` out still match, and a
    /// server the user configured on `:8443` still fetches its own icons.
    nonisolated static func matches(authority: String, url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        guard let candidate = url.host(percentEncoded: false) else { return false }
        let configured = split(authority)
        guard normalized(candidate) == normalized(configured.host) else { return false }
        return (url.port ?? defaultHTTPSPort) == configured.port
    }

    /// The authority string `matches(authority:url:)` expects, for a configured
    /// server URL. Nil for a URL with no host.
    ///
    /// An IPv6 literal is bracketed, because that is the only way `::1` with a
    /// port stays distinguishable from `::1` without one.
    nonisolated static func authority(of url: URL) -> String? {
        guard let host = url.host(percentEncoded: false) else { return nil }
        let name = host.contains(":") ? "[\(host)]" : host
        guard let port = url.port else { return name }
        return "\(name):\(port)"
    }

    /// Splits `host`, `host:port`, `[v6]` or `[v6]:port` into a host and a port,
    /// defaulting the port to 443.
    ///
    /// A bare IPv6 literal is all colons and no port, so a colon only separates
    /// a port when it follows a `]` or is the only one in the string. Reading
    /// `::1` as host `::` on port 1 would compare the configured server against
    /// a name it never names.
    private nonisolated static func split(_ authority: String) -> (host: String, port: Int) {
        if authority.hasPrefix("["), let close = authority.firstIndex(of: "]") {
            let name = String(authority[authority.index(after: authority.startIndex)..<close])
            let rest = authority[authority.index(after: close)...]
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()) else {
                return (name, defaultHTTPSPort)
            }
            return (name, port)
        }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let port = Int(parts[1]) else {
            return (authority, defaultHTTPSPort)
        }
        return (String(parts[0]), port)
    }

    private nonisolated static let defaultHTTPSPort = 443

    private nonisolated static func normalized(_ host: String) -> String {
        var name = host.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        return name
    }
}

// MARK: - Redirect policy

/// Keeps a favicon fetch on the host it started from.
///
/// The narrower sibling of `PublicHostRedirectPolicy`: that one asks whether a
/// destination is private, this one asks whether it is *the* destination. For an
/// icon there is no reason to leave the configured server at all, and a string
/// comparison has no address-classification edge cases to get wrong.
///
/// **One instance per fetch**, matching the policy it mirrors, so the host it is
/// enforcing is the host that fetch was started for.
nonisolated final class SameHostRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let authority: String

    init(authority: String) {
        self.authority = authority
    }

    /// The completion-handler spelling, for the reason `PublicHostRedirectPolicy`
    /// documents at length: the `async` form crashes SILGen emitting its
    /// Objective-C thunk, and this spelling cannot silently not be called.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, FaviconLoader.matches(authority: authority, url: url) else {
            // Refusing hands the redirect response back to the caller, which
            // fails the status check and lands the feed on the fallback glyph.
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
