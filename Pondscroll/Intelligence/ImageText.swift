//
//  ImageText.swift
//  Pondscroll
//

import Foundation
import ImageIO
import Vision

/// Which of an article's images are worth reading the text out of (#118).
///
/// A web comic's feed item is an image and a sentence — Licherally sends one
/// line of description and a single `<img>`, xkcd sends nothing but the
/// `<img>` — so the word count the reader shows for one is a handful of words
/// and "1 min read", when the words a reader actually reads are all in the
/// picture. Recognising them is what makes the estimate mean something there.
///
/// **Only bodies that are mostly picture.** Recognition costs a second download
/// of every image it reads (the web view's cache is its own and cannot be read
/// from here), so it is kept to the shape a comic has: few words, few images.
/// An ordinary article with a photo in it is never touched.
nonisolated enum ComicImages {

    /// Above this many words of text, the body is an article that happens to
    /// carry images, and its own count already describes it.
    static let maximumTextWords = 150

    /// Above this many images, the body is a gallery rather than a comic, and
    /// reading every photo in it would cost far more than it adds.
    static let maximumImages = 6

    /// The images in `html` to recognise text in, in document order, or none.
    ///
    /// `textWords` is the count the reader has already taken from the body's
    /// text; passing it in rather than re-scanning keeps this cheap enough to run
    /// on every open. `baseURL` is the article's own address, which is what the
    /// web view resolves a relative `src` against too.
    ///
    /// Only `https` survives, because that is all `PrivateNetworkGuard` lets the
    /// fetch reach, and an image the fetch would refuse is one not worth listing.
    static func candidates(in html: String, textWords: Int, baseURL: URL?) -> [URL] {
        guard textWords <= maximumTextWords else { return [] }

        var seen = Set<URL>()
        var urls: [URL] = []
        for source in imageSources(in: html) {
            guard let url = URL(string: source, relativeTo: baseURL)?.absoluteURL,
                  url.scheme?.lowercased() == "https",
                  seen.insert(url).inserted else { continue }
            urls.append(url)
        }
        return urls.count <= maximumImages ? urls : []
    }

    /// Every `<img src>` in the markup, entity-decoded.
    ///
    /// A pattern rather than a parser, on `ArticlePlainText`'s reasoning: the
    /// feed body is already HTML the reader renders as-is, and all this needs
    /// is the one attribute. Quoted and unquoted values are both accepted,
    /// since both are what browsers accept.
    private static func imageSources(in html: String) -> [String] {
        html.matches(of: imageSourcePattern).compactMap { match in
            let raw = match.output.1 ?? match.output.2 ?? match.output.3
            guard let raw else { return nil }
            let value = decodedEntities(String(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
    }

    nonisolated(unsafe) private static let imageSourcePattern =
        #/<img\b[^>]*?\ssrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/#.ignoresCase()

    /// The entities a URL in an attribute actually carries. `&amp;` is by far
    /// the common one — every query string written into HTML has it.
    private static func decodedEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&#x26;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}

/// Counts the words printed in a set of images.
///
/// A protocol so the reader's model can be tested without the network or
/// Vision, and so a test launch can leave it out entirely.
nonisolated protocol ImageTextCounting: Sendable {
    /// The total number of words recognised across `images`. An image that
    /// can't be fetched or read contributes nothing rather than failing the
    /// whole count — the estimate is still better for the ones that worked.
    func wordCount(in images: [URL]) async -> Int
}

/// Fetches images and reads their text on the device, with Vision.
///
/// **Nothing leaves the device but the image request itself**, which is the
/// same request the reader's web view makes for the same picture. Recognition
/// is Vision's on-device text recogniser.
///
/// The fetch is held to the same rules as full-text extraction: `https` to a
/// public host only, re-checked on every redirect, with a ceiling on the size.
/// The address comes from the feed, so it gets no more trust than the
/// article link does.
///
/// An actor because it keeps a cache: the same comic is opened, closed and
/// reopened, and a count already taken costs nothing to keep.
actor ImageTextCounter: ImageTextCounting {

    /// Far above any comic page — xkcd's large strips are a few hundred
    /// kilobytes — and far below what would hurt to buffer.
    static let maximumBytes = 8 * 1_024 * 1_024

    /// Images smaller than this on their short side are icons, buttons, avatars
    /// and tracking pixels. None of them carry text worth counting, and a 1×1
    /// pixel is not worth a Vision request.
    static let minimumSide = 120

    /// The longest side handed to Vision. A comic is drawn to be read at screen
    /// size, so this loses nothing legible, and it caps the decode of an image
    /// that declares enormous dimensions.
    static let maximumSide = 4_096

    /// Observations Vision is less sure of than this are mostly texture in the
    /// art read as letters.
    static let minimumConfidence: Float = 0.5

    /// How many counts to keep. Each entry is a URL and an integer, so this is
    /// about bounding growth over a long session rather than saving memory.
    static let cacheLimit = 500

    private let session: URLSession
    private var cache: [URL: Int] = [:]

    init(session: URLSession = .keepingNothing) {
        self.session = session
    }

    func wordCount(in images: [URL]) async -> Int {
        var total = 0
        for url in images {
            if Task.isCancelled { break }
            total += await count(url)
        }
        return total
    }

    private func count(_ url: URL) async -> Int {
        if let cached = cache[url] { return cached }
        // A failure is not cached: it is far more likely to be the network
        // than the image, and the next open should get another try.
        guard let data = try? await fetch(url),
              let words = try? await Self.words(inImageData: data) else { return 0 }
        if cache.count >= Self.cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[url] = words
        return words
    }

    private func fetch(_ url: URL) async throws -> Data {
        try await PrivateNetworkGuard.validate(url)
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        // One per fetch, for the reason `LocalReadability.fetchPage` gives.
        let redirectPolicy = PublicHostRedirectPolicy()
        let (data, http) = try await BoundedResponse.data(
            for: request,
            on: session,
            delegate: redirectPolicy,
            limit: Self.maximumBytes
        )
        // A refused redirect comes back as the 3xx itself, so anything outside
        // 2xx — refused hop, missing image, error page — is not an image.
        guard (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    /// How many words Vision reads in one encoded image.
    ///
    /// Static and separate from the fetch so a test can hand it an image it
    /// drew itself, with no network in the way.
    static func words(inImageData data: Data) async throws -> Int {
        guard let image = decoded(data) else { return 0 }
        guard min(image.width, image.height) >= minimumSide else { return 0 }

        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: image)

        return observations.reduce(0) { total, observation in
            guard let best = observation.topCandidates(1).first,
                  best.confidence >= minimumConfidence else { return total }
            return total + best.string.split(whereSeparator: \.isWhitespace).count
        }
    }

    /// The first frame, scaled down to `maximumSide` when it is larger.
    ///
    /// The thumbnail call rather than a full decode, so the size cap applies
    /// before the pixels are allocated rather than after.
    private static func decoded(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
