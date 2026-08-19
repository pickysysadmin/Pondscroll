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
/// Not part of `GReaderClient`: these are ordinary image requests to whatever
/// host FreshRSS proxies them through, carrying no credentials.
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
    @discardableResult
    func fetchMissing(for snapshots: [FeedSnapshot]) async -> Bool {
        var didWrite = false
        for snapshot in snapshots where needsFetch(snapshot) {
            if await fetch(snapshot) { didWrite = true }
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

    private func fetch(_ snapshot: FeedSnapshot) async -> Bool {
        guard let url = snapshot.iconURL else { return false }
        // Same transport rule as the API: https only, no exceptions. A feed
        // advertising an http icon simply gets the fallback glyph.
        guard url.scheme?.lowercased() == "https" else {
            failed.insert(snapshot.id)
            return false
        }

        inFlight.insert(snapshot.id)
        defer { inFlight.remove(snapshot.id) }

        do {
            let (bytes, response) = try await session.bytes(from: url)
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
