//
//  DuplicateImagePruner.swift
//  Pondscroll
//

import Foundation

/// Removes the copies of an article's image that the *server* added, not the
/// publisher.
///
/// **What is actually happening, because it looks like a feed bug and isn't.**
/// A feed item can carry its lead image out of band — an RSS `<enclosure>`, or
/// a Media RSS `<media:content>` — instead of, or as well as, inside the body.
/// FreshRSS renders those out-of-band images back *into* the body when it
/// serves an item over the Google Reader API, appending a
/// `<figure class="enclosure">` after the article's own markup. Nothing in the
/// protocol says it must, and nothing in the app asked it to: by the time
/// `GReaderDTOs` sees the item, the extra `<img>` is indistinguishable from one
/// the publisher wrote. That is why this is a filter over the body rather than
/// a decision made where enclosures are parsed — this app never parses one.
///
/// Two shapes reach the reader as a visible duplicate, and they need different
/// tests, which is why there are two rules rather than one:
///
/// - **Two crops of one photo, stacked.** Ars Technica sends a single
///   `<media:content>` with a `<media:thumbnail>` child. FreshRSS renders
///   *both* — a 500x500 square crop and the 1152x648 original — one after the
///   other inside one figure. The article body itself has no images at all, so
///   the whole duplicate lives in the figure. `thumbnailRule` handles it, and
///   it is structural: FreshRSS labels the crop `class="enclosure-thumbnail"`,
///   so there is no need to guess from the URLs which of the two is the one
///   worth keeping. Guessing would get it backwards — the crop comes *first*,
///   so "keep the first" would keep the square thumbnail and drop the photo.
///
/// - **The body's own lead image, repeated at the end.** Fix The News (a
///   Substack) opens the body with the image and also declares it as the
///   enclosure, so it lands at the top and again at the bottom. Nothing
///   structural separates the two — both are ordinary `<img>` — so this one is
///   settled on identity, by `key(forSource:)`.
///
/// **Only enclosure figures lose an image; the body never does.** A publisher
/// that repeats an image on purpose — a section divider, a recurring logo — is
/// making a layout decision, and a general "drop every repeat" pass would
/// silently undo it. The duplicate in this issue is always the server's copy,
/// and the server's copy is always the one in the figure, so that is the only
/// place an image is taken from.
///
/// Runs before `HTMLSanitizer`, and has to: the sanitizer's attribute
/// allow-list has no `class`, and `enclosure` and `enclosure-thumbnail` are
/// the entire basis of both rules. After it runs, they are gone.
nonisolated enum DuplicateImagePruner {

    /// Containers FreshRSS has used for an enclosure block. Current builds emit
    /// `figure`; older ones emitted `div`, and a store synced against one is
    /// still a store this reads from.
    private static let enclosureContainers: Set<String> = ["figure", "div"]

    /// Elements that make an enclosure figure worth keeping even with no image
    /// left in it — a podcast episode's player, or a link to the file. Without
    /// this, `emptyFigureRule` would take an audio enclosure's whole block on
    /// the grounds that it holds no images, which it never did.
    private static let standaloneMedia: Set<String> = [
        "audio", "video", "iframe", "object", "embed", "a"
    ]

    /// The body with the server's duplicate images removed.
    ///
    /// **Returns the input unchanged when there is no enclosure figure**, which
    /// is the common case and the reason the check is first: this runs once per
    /// item per sync, and a feed like BleepingComputer — no enclosures at all —
    /// should pay a substring search rather than a parse. A body that *does*
    /// carry one pays the full walk, which is linear and allocates only the
    /// output.
    static func pruned(_ html: String) -> String {
        guard html.range(of: "enclosure", options: .caseInsensitive) != nil else { return html }

        let scan = scanned(html)
        guard !scan.figures.isEmpty else { return html }

        let dropped = imagesToDrop(in: scan)
        guard !dropped.isEmpty else { return html }

        return emitted(html, scan: scan, dropping: dropped)
    }

    // MARK: - Model

    /// One `<img>` tag, as the walk found it.
    private struct Image {
        /// The tag itself, `<img` through `>`, which is what gets removed.
        let range: Range<String.Index>
        /// What decides whether a later copy is the same picture. Empty for an
        /// image with no usable `src`, which is never matched against anything.
        let key: String
        /// FreshRSS's own label for the square crop it derived from
        /// `<media:thumbnail>`.
        let isThumbnail: Bool
        /// Index into `figures`, or nil for an image in the article's own body.
        let figure: Int?
    }

    /// One enclosure block.
    private struct Figure {
        /// The whole element, opening `<` through the closing `>`, so removing
        /// it takes the credit line and the wrapper paragraphs with it.
        ///
        /// Zero-width until the closing tag is found — see `isClosed`.
        var range: Range<String.Index>
        /// Indices into `images`, in document order.
        var imageIndices: [Int] = []
        /// Whether the block holds media that stands on its own.
        var hasStandaloneMedia = false
        /// Whether the walk ever reached the closing tag.
        ///
        /// A body cut mid-tag by `GReaderDTOs`' content cap can end inside an
        /// enclosure, and then how far the element ran is a guess. Its images
        /// are still duplicates and still come out; only the wrapper is spared,
        /// because "remove the figure" over a provisional range would remove
        /// nothing and leave a frame with no picture in it.
        var isClosed = false
    }

    private struct Scan {
        var images: [Image] = []
        var figures: [Figure] = []
    }

    // MARK: - Rules

    /// The indices in `scan.images` whose tags come out.
    ///
    /// One pass in document order, because the second rule is about what has
    /// already been *shown*: an image is a duplicate only of something the
    /// reader has already scrolled past, and a thumbnail dropped by the first
    /// rule was never shown and so can't be what a later image duplicates.
    private static func imagesToDrop(in scan: Scan) -> Set<Int> {
        var dropped: Set<Int> = []
        var seen: Set<String> = []

        for (index, image) in scan.images.enumerated() {
            guard let figure = image.figure else {
                // The article's own image. Never removed, always counted: it is
                // what the enclosure copy below will be recognised against.
                if !image.key.isEmpty { seen.insert(image.key) }
                continue
            }

            if thumbnailRule(image, figure: scan.figures[figure], in: scan) {
                dropped.insert(index)
                continue
            }
            if !image.key.isEmpty, seen.contains(image.key) {
                dropped.insert(index)
                continue
            }
            if !image.key.isEmpty { seen.insert(image.key) }
        }
        return dropped
    }

    /// Whether this image is a derived crop standing next to the picture it was
    /// cropped from.
    ///
    /// The second half of the test is what keeps a thumbnail-only enclosure —
    /// a feed that sends `<media:thumbnail>` and nothing else — showing its one
    /// image rather than none.
    private static func thumbnailRule(_ image: Image, figure: Figure, in scan: Scan) -> Bool {
        image.isThumbnail && figure.imageIndices.contains { !scan.images[$0].isThumbnail }
    }

    /// Whether a figure has become an empty frame around a caption.
    ///
    /// A figure whose images have all been removed has nothing left but the
    /// wrapper paragraphs and, sometimes, a credit line — and a credit for a
    /// picture that is no longer under it reads as a stray line of text. The
    /// figure goes with the last image, unless it is holding something an image
    /// rule never had a claim on.
    private static func emptyFigureRule(_ figure: Figure, dropping dropped: Set<Int>) -> Bool {
        figure.isClosed
            && !figure.imageIndices.isEmpty
            && !figure.hasStandaloneMedia
            && figure.imageIndices.allSatisfy { dropped.contains($0) }
    }

    // MARK: - Emit

    /// Copies the body, skipping what the rules took.
    ///
    /// The ranges are built here rather than during the walk because a dropped
    /// figure *contains* its dropped images: emitting both would mean skipping
    /// overlapping ranges. Taking the figure whole and letting it stand for its
    /// images keeps the removals disjoint and in document order, which is all
    /// the copy loop below needs to be a single forward pass.
    private static func emitted(_ html: String, scan: Scan, dropping dropped: Set<Int>) -> String {
        var removals: [Range<String.Index>] = []
        var absorbed: Set<Int> = []

        for figure in scan.figures where emptyFigureRule(figure, dropping: dropped) {
            removals.append(figure.range)
            absorbed.formUnion(figure.imageIndices)
        }
        for index in dropped where !absorbed.contains(index) {
            removals.append(scan.images[index].range)
        }
        removals.sort { $0.lowerBound < $1.lowerBound }

        var out = ""
        out.reserveCapacity(html.count)
        var i = html.startIndex
        for removal in removals {
            // A figure removed whole can sit inside a range already emitted only
            // if the markup nested two of them, which the walk does not record —
            // but a guard costs nothing and a negative range would trap.
            guard removal.lowerBound >= i else { continue }
            out.append(contentsOf: html[i..<removal.lowerBound])
            i = removal.upperBound
        }
        out.append(contentsOf: html[i...])
        return out
    }

    // MARK: - Walk

    /// Finds every `<img>` and every enclosure block in one forward pass.
    ///
    /// **Walks the string, and never copies it** — the same constraint
    /// `HTMLSanitizer.sanitize` documents, for the same reason: the body is as
    /// large as a publisher chooses, and `Array(html)` is 16 bytes a character
    /// before any work starts.
    ///
    /// The nesting this tracks is deliberately shallow. Only the depth of the
    /// *enclosure container's own tag name* is counted, so a `<div>` inside a
    /// `<figure class="enclosure">` cannot close it early and a nested
    /// `<figure>` inside one is counted as the figure it is. Everything else in
    /// the block is read flat, which is all either rule asks about.
    private static func scanned(_ html: String) -> Scan {
        var scan = Scan()
        var openFigure: (name: String, start: String.Index, index: Int)?
        var depth = 0

        let end = html.endIndex
        var i = html.startIndex

        while i < end {
            guard html[i] == "<" else {
                i = html.index(after: i)
                continue
            }
            let tagStart = i
            let afterAngle = html.index(after: i)
            let next = afterAngle < end ? html[afterAngle] : " "

            if next == "!" {
                i = skipBogusMarkup(html, from: i)
                continue
            }
            if next == "?" {
                i = skipTo(">", in: html, from: afterAngle)
                continue
            }
            if next == "/" {
                let (name, afterName) = readName(html, from: offset(tagStart, by: 2, in: html))
                i = skipTo(">", in: html, from: afterName)
                guard let figure = openFigure, name == figure.name else { continue }
                depth -= 1
                if depth == 0 {
                    scan.figures[figure.index].range = figure.start..<i
                    scan.figures[figure.index].isClosed = true
                    openFigure = nil
                }
                continue
            }
            guard next.isLetter else {
                i = afterAngle
                continue
            }

            let (name, afterName) = readName(html, from: afterAngle)
            // Script and style hold text that is not markup. Reading it as
            // markup is how a `<figure class="enclosure">` written *about* this
            // filter, in a code sample, would be treated as one.
            if name == "script" || name == "style" {
                i = skipRawText(named: name, in: html, from: afterName)
                continue
            }
            let (attributes, afterTag) = readAttributes(html, from: afterName)
            i = afterTag

            if name == "img" {
                let image = Image(
                    range: tagStart..<afterTag,
                    key: key(forSource: attributes["src"] ?? ""),
                    isThumbnail: hasClass("enclosure-thumbnail", in: attributes["class"]),
                    figure: openFigure?.index
                )
                if let figure = openFigure {
                    scan.figures[figure.index].imageIndices.append(scan.images.count)
                }
                scan.images.append(image)
                continue
            }
            if let figure = openFigure, standaloneMedia.contains(name) {
                scan.figures[figure.index].hasStandaloneMedia = true
            }
            guard enclosureContainers.contains(name) else { continue }

            if let figure = openFigure {
                if name == figure.name { depth += 1 }
                continue
            }
            guard hasClass("enclosure", in: attributes["class"]) else { continue }
            scan.figures.append(Figure(range: tagStart..<tagStart))
            openFigure = (name: name, start: tagStart, index: scan.figures.count - 1)
            depth = 1
        }

        return scan
    }

    // MARK: - Identity

    /// What makes two `src` values the same picture.
    ///
    /// **The naive test — compare the URLs — fails on the case that prompted
    /// this.** An image CDN encodes its transform in the URL, so the body's copy
    /// and the enclosure's copy of one photo differ by a resize directive and
    /// nothing else:
    ///
    ///     …/image/fetch/$s_!A78r!,w_2400,c_limit,f_auto,…/https%3A%2F%2F…_1920x1080.jpeg
    ///     …/image/fetch/$s_!A78r!,f_auto,…/https%3A%2F%2F…_1920x1080.jpeg
    ///
    /// What the two share is the origin URL the CDN is fetching, carried
    /// percent-encoded inside the path — byte for byte identical in both. So
    /// the key is that inner URL where there is one, and the URL itself where
    /// there isn't.
    ///
    /// **Nothing else is normalised, on purpose.** The tempting next step is to
    /// strip a `-500x500` before the extension, or to drop the query string, so
    /// that more variants of one image collapse together. Both can collide two
    /// genuinely different pictures — `photo.php?id=1` and `photo.php?id=2` are
    /// the same URL without their query — and the cost of a collision here is
    /// an image the reader never sees. A missed duplicate is the failure worth
    /// having.
    static func key(forSource source: String) -> String {
        var value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        // Attribute values arrive entity-encoded; a URL's separators are what
        // that reaches in practice.
        value = value.replacingOccurrences(of: "&amp;", with: "&")
        // A fragment addresses a place in a document and never a different
        // image, so two URLs differing only there are one picture.
        if let hash = value.firstIndex(of: "#") { value = String(value[..<hash]) }

        // Innermost wins, and it is found by repeating rather than by looking
        // for the last match once: a URL proxied twice carries one encoded URL
        // inside another.
        while let inner = embeddedURL(in: value), inner != value {
            value = inner
        }
        return value
    }

    /// The percent-encoded absolute URL carried inside `value`, decoded, or nil.
    ///
    /// Reads from the *last* encoded scheme so that a proxy chain resolves from
    /// the inside out, and stops at the first raw `&`, which cannot belong to
    /// the encoded URL — inside one it would be `%26` — and so can only be the
    /// separator before the next query parameter.
    private static func embeddedURL(in value: String) -> String? {
        var found: Range<String.Index>?
        for scheme in ["https%3a%2f%2f", "http%3a%2f%2f"] {
            var searchFrom = value.startIndex
            while let range = value.range(
                of: scheme,
                options: .caseInsensitive,
                range: searchFrom..<value.endIndex
            ) {
                if found.map({ range.lowerBound > $0.lowerBound }) ?? true { found = range }
                searchFrom = range.upperBound
            }
        }
        guard let found else { return nil }

        var tail = value[found.lowerBound...]
        if let ampersand = tail.firstIndex(of: "&") { tail = tail[..<ampersand] }
        return String(tail).removingPercentEncoding
    }

    /// Whether `value` carries `name` as one of its whitespace-separated class
    /// tokens, rather than merely containing the word — `enclosure-thumbnail`
    /// contains `enclosure`, and the two mean opposite things here.
    private static func hasClass(_ name: String, in value: String?) -> Bool {
        guard let value else { return false }
        return value.split(whereSeparator: { $0.isWhitespace }).contains { $0 == name }
    }

    // MARK: - Tokens

    /// Comments, doctypes and CDATA, skipped. Mirrors `HTMLSanitizer`'s reading
    /// of the same constructs so the two passes agree on where markup starts.
    private static func skipBogusMarkup(_ html: String, from start: String.Index) -> String.Index {
        let end = html.endIndex
        if matches("<!--", in: html, at: start) {
            var i = offset(start, by: 4, in: html)
            while i < end {
                if html[i] == "-", matches("-->", in: html, at: i) {
                    return offset(i, by: 3, in: html)
                }
                i = html.index(after: i)
            }
            return end
        }
        return skipTo(">", in: html, from: offset(start, by: 2, in: html))
    }

    private static func skipRawText(
        named name: String,
        in html: String,
        from start: String.Index
    ) -> String.Index {
        let end = html.endIndex
        var i = start
        while i < end {
            if html[i] == "<", matches("</\(name)", in: html, at: i) {
                return skipTo(">", in: html, from: offset(i, by: 2, in: html))
            }
            i = html.index(after: i)
        }
        return end
    }

    /// Reads an element or attribute name, on `HTMLSanitizer.readName`'s
    /// grammar and for a reason this filter feels more sharply than that one:
    /// stopping a name at `-` would read `data-src="…"` as an `src`, and hand
    /// `key(forSource:)` a URL the renderer is never going to load.
    private static func readName(_ html: String, from start: String.Index) -> (String, String.Index) {
        let end = html.endIndex
        var i = start
        var name = ""
        while i < end {
            let c = html[i]
            guard c.isLetter || c.isNumber || c == "-" || c == "_" || c == ":" else { break }
            name.append(c)
            i = html.index(after: i)
        }
        return (name.lowercased(), i)
    }

    /// The tag's attributes, lower-cased by name, and the index past its `>`.
    ///
    /// A dictionary rather than the ordered list `HTMLSanitizer` builds: that
    /// filter re-emits attributes and so must preserve order and duplicates,
    /// while this one only ever asks two questions of a tag.
    private static func readAttributes(
        _ html: String,
        from start: String.Index
    ) -> ([String: String], String.Index) {
        let end = html.endIndex
        var attributes: [String: String] = [:]
        var i = start
        while i < end {
            while i < end, html[i].isWhitespace || html[i] == "/" { i = html.index(after: i) }
            guard i < end else { break }
            if html[i] == ">" { return (attributes, html.index(after: i)) }

            let (name, afterName) = readName(html, from: i)
            guard !name.isEmpty else {
                i = html.index(after: i)
                continue
            }
            i = afterName
            while i < end, html[i].isWhitespace { i = html.index(after: i) }
            guard i < end, html[i] == "=" else { continue }
            i = html.index(after: i)
            while i < end, html[i].isWhitespace { i = html.index(after: i) }
            let (value, afterValue) = readValue(html, from: i)
            // First spelling wins, matching how a parser resolves a repeated
            // attribute.
            if attributes[name] == nil { attributes[name] = value }
            i = afterValue
        }
        return (attributes, end)
    }

    private static func readValue(_ html: String, from start: String.Index) -> (String, String.Index) {
        let end = html.endIndex
        guard start < end else { return ("", start) }
        let quote = html[start]
        var i = start
        var value = ""
        if quote == "\"" || quote == "'" {
            i = html.index(after: i)
            while i < end, html[i] != quote {
                value.append(html[i])
                i = html.index(after: i)
            }
            return (value, i < end ? html.index(after: i) : end)
        }
        while i < end, !html[i].isWhitespace, html[i] != ">" {
            value.append(html[i])
            i = html.index(after: i)
        }
        return (value, i)
    }

    private static func skipTo(
        _ character: Character,
        in html: String,
        from start: String.Index
    ) -> String.Index {
        let end = html.endIndex
        var i = start
        while i < end {
            if html[i] == character { return html.index(after: i) }
            i = html.index(after: i)
        }
        return end
    }

    private static func matches(_ text: String, in html: String, at index: String.Index) -> Bool {
        let end = html.endIndex
        var i = index
        for character in text {
            guard i < end, html[i].lowercased() == character.lowercased() else { return false }
            i = html.index(after: i)
        }
        return true
    }

    private static func offset(_ index: String.Index, by distance: Int, in html: String) -> String.Index {
        html.index(index, offsetBy: distance, limitedBy: html.endIndex) ?? html.endIndex
    }
}
