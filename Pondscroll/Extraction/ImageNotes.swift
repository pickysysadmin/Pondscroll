//
//  ImageNotes.swift
//  Pondscroll
//

import Foundation

/// Puts an image's hover text under it, folded away until it's asked for (#119).
///
/// **The `title` attribute, not `alt`.** xkcd puts its joke in the image's
/// `title`: the text a desktop browser shows when the pointer rests on the
/// picture. A touch screen has no hover, so in the reader it was simply gone.
/// `alt` is the other
/// attribute people mean by "alt text", and it is left where it is on purpose —
/// on a news site it is a description written for screen readers, VoiceOver
/// already reads it, and drawing it under every photo would bury the article
/// in captions nobody asked to see.
///
/// **A `<details>`, collapsed.** The reader runs no content JavaScript, and a
/// disclosure is the one interactive control WebKit draws without any — and
/// VoiceOver announces it as a collapsed button. Collapsed because the text is
/// often a punchline, and the comic should be read before it.
///
/// **Runs when the article is shown, on the sanitized body**, rather than in
/// `HTMLSanitizer` or at sync. A pass at sync would only reach articles synced
/// after it shipped, and the sanitizer is the app's one security filter, with
/// no business deciding layout. The markup it adds is written here out of
/// literals, the way `EmbedPlaceholder` writes its card, and the sanitizer's
/// `class` ban is what keeps a body from spelling `.reader-image-note` itself.
///
/// **Where the note goes**, so that it sits under the picture and never inside
/// something that would swallow the tap or break the layout:
///
/// - inside a `<figure>`: just before `</figure>`, which is below the caption;
/// - inside an `<a>`, `<picture>` or `<p>`: after the outermost of those closes,
///   so a tap on the note opens it instead of following the link, and a block
///   element doesn't split the paragraph it would otherwise land in;
/// - anywhere else: straight after the `<img>`.
nonisolated enum ImageNotes {

    static let noteClass = "reader-image-note"
    static let label = "Hover text"

    /// `html` with a collapsed note after each image whose `title` says
    /// something its caption and the article's title don't already.
    ///
    /// Returns the input unchanged when no image has a title, which is most
    /// bodies — the substring check up front keeps those to one search.
    static func annotated(_ html: String, articleTitle: String) -> String {
        guard html.range(of: "title", options: .caseInsensitive) != nil else { return html }

        let insertions = scanned(html, articleTitle: normalized(articleTitle))
        guard !insertions.isEmpty else { return html }

        var out = ""
        out.reserveCapacity(html.utf8.count + insertions.count * 96)
        var i = html.startIndex
        for insertion in insertions {
            out.append(contentsOf: html[i..<insertion.at])
            out.append(contentsOf: insertion.markup)
            i = insertion.at
        }
        out.append(contentsOf: html[i...])
        return out
    }

    /// The markup for one note. `text` is the attribute value as the body
    /// carries it — still entity-encoded, so `&amp;` stays `&amp;` and renders
    /// as `&`. Only the characters that could open or close a tag are escaped:
    /// that is what keeps a title from becoming markup.
    static func markup(for text: String) -> String {
        let safe = text
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<details class=\"\(noteClass)\"><summary>\(label)</summary><p>\(safe)</p></details>"
    }

    // MARK: - Walk

    private struct Insertion {
        let at: String.Index
        let markup: String
    }

    /// An image's note, waiting for the point it can be written at.
    private struct Note {
        let text: String
        /// Compared against the figure's caption once that has been read.
        let key: String
    }

    /// One open `<figure>`. Its notes wait for `</figure>`, and its caption's
    /// text is gathered on the way so a title that only repeats it is dropped.
    private struct Figure {
        var depth = 1
        var notes: [Note] = []
        var caption = ""
        var captionDepth = 0
    }

    /// Wrappers a note has to be written after rather than inside.
    private static let wrappers: Set<String> = ["a", "picture", "p"]

    /// Start tags that end an open paragraph, per the HTML parser.
    private static let paragraphClosers: Set<String> = [
        "p", "div", "figure", "section", "article", "main", "blockquote", "pre",
        "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "dl", "table", "hr", "details"
    ]

    /// One forward pass over the body, collecting where each note goes.
    ///
    /// **Walks the string, and never copies it**, for the reason
    /// `HTMLSanitizer.sanitize` gives: the body is as large as a publisher
    /// chooses. The nesting tracked is only what placement needs — the depth of
    /// the outermost figure, and of the wrappers around the current image.
    private static func scanned(_ html: String, articleTitle: String) -> [Insertion] {
        var insertions: [Insertion] = []
        var figure: Figure?
        /// Depths of the open wrappers, by name. Only consulted while a note
        /// is waiting for them, but always kept so one opened before the image
        /// is known about.
        var depths: [String: Int] = [:]
        /// Notes outside a figure, waiting for every wrapper to close.
        var waiting: [Note] = []

        let end = html.endIndex
        var i = html.startIndex

        func flushWaiting(at index: String.Index) {
            guard !waiting.isEmpty else { return }
            insertions.append(Insertion(at: index, markup: waiting.map { markup(for: $0.text) }.joined()))
            waiting.removeAll()
        }
        var anyWrapperOpen: Bool { depths.values.contains { $0 > 0 } }

        while i < end {
            guard html[i] == "<" else {
                if let current = figure, current.captionDepth > 0 {
                    figure?.caption.append(html[i])
                }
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
            if next == "/" {
                let (name, afterName) = readName(html, from: offset(tagStart, by: 2, in: html))
                i = skipTo(">", in: html, from: afterName)

                if name == "figure", var current = figure {
                    current.depth -= 1
                    if current.depth == 0 {
                        let caption = normalized(current.caption)
                        let notes = current.notes.filter { caption.isEmpty || $0.key != caption }
                        if !notes.isEmpty {
                            insertions.append(Insertion(at: tagStart, markup: notes.map { markup(for: $0.text) }.joined()))
                        }
                        figure = nil
                    } else {
                        figure = current
                    }
                    continue
                }
                if name == "figcaption", let current = figure, current.captionDepth > 0 {
                    figure?.captionDepth -= 1
                    figure?.caption.append(" ")
                    continue
                }
                if wrappers.contains(name), let depth = depths[name], depth > 0 {
                    depths[name] = depth - 1
                    if !anyWrapperOpen { flushWaiting(at: i) }
                }
                continue
            }
            guard next.isLetter else {
                i = afterAngle
                continue
            }

            let (name, afterName) = readName(html, from: afterAngle)
            if name == "script" || name == "style" {
                i = skipRawText(named: name, in: html, from: afterName)
                continue
            }
            let (attributes, afterTag, selfClosed) = readAttributes(html, from: afterName)
            i = afterTag

            // A block start closes an open `<p>` whether or not the body ever
            // wrote `</p>` — that is the parser's rule, and without following
            // it a note waiting on the paragraph would drift to the very end.
            if paragraphClosers.contains(name), let depth = depths["p"], depth > 0 {
                depths["p"] = 0
                if !anyWrapperOpen { flushWaiting(at: tagStart) }
            }

            switch name {
            case "img":
                guard let note = note(for: attributes, articleTitle: articleTitle) else { continue }
                if figure != nil {
                    figure?.notes.append(note)
                } else if anyWrapperOpen {
                    waiting.append(note)
                } else {
                    insertions.append(Insertion(at: afterTag, markup: markup(for: note.text)))
                }
            case "figure":
                if figure != nil {
                    figure?.depth += 1
                } else {
                    // A note waiting on an `<a>` or `<p>` that a figure has now
                    // opened inside goes here, ahead of the figure, rather than
                    // after a wrapper that may never be closed.
                    flushWaiting(at: tagStart)
                    figure = Figure()
                }
            case "figcaption":
                if figure != nil { figure?.captionDepth += 1 }
            default:
                // Void-style `<p/>` opens nothing that will ever be closed.
                if wrappers.contains(name), !selfClosed {
                    depths[name, default: 0] += 1
                }
            }
        }

        // A body cut short by `GReaderDTOs`' content cap can end with a
        // wrapper or a figure still open. The notes go at the end rather than
        // nowhere.
        flushWaiting(at: end)
        if let figure, !figure.notes.isEmpty {
            insertions.append(Insertion(at: end, markup: figure.notes.map { markup(for: $0.text) }.joined()))
        }
        return insertions.sorted { $0.at < $1.at }
    }

    /// The note an image earns, or nil when its title adds nothing.
    private static func note(for attributes: [String: String], articleTitle: String) -> Note? {
        guard let raw = attributes["title"] else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = normalized(text)
        guard !key.isEmpty else { return nil }
        // The article's name, which the headline already shows.
        //
        // **A title that matches the `alt` is kept.** That rule was here, to
        // drop a CMS copying one attribute into the other, and it dropped
        // xkcd: FreshRSS delivers its strips with the joke in both. A folded
        // copy of a photo's description costs one closed line; losing the
        // case this exists for costs the feature.
        if key == articleTitle { return nil }
        return Note(text: text, key: key)
    }

    // MARK: - Comparison

    /// Text reduced to what two spellings of one sentence share: entities
    /// decoded, whitespace collapsed, case folded.
    static func normalized(_ text: String) -> String {
        decodedEntities(text)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    /// The entities a sentence carries in practice: every numeric form, and
    /// the named ones a title is written with. Only used for comparison — the
    /// note itself keeps the body's own spelling.
    private static func decodedEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var out = ""
        let end = value.endIndex
        var i = value.startIndex
        while i < end {
            guard value[i] == "&",
                  let semicolon = value[i...].prefix(12).firstIndex(of: ";") else {
                out.append(value[i])
                i = value.index(after: i)
                continue
            }
            let body = value[value.index(after: i)..<semicolon]
            if let decoded = decodedEntity(body) {
                out.append(decoded)
                i = value.index(after: semicolon)
            } else {
                out.append(value[i])
                i = value.index(after: i)
            }
        }
        return out
    }

    private static func decodedEntity(_ body: Substring) -> Character? {
        if body.hasPrefix("#x") || body.hasPrefix("#X") {
            return UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map(Character.init)
        }
        if body.hasPrefix("#") {
            return UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map(Character.init)
        }
        return namedEntities[body.lowercased()]
    }

    private static let namedEntities: [String: Character] = [
        "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ",
        "rsquo": "\u{2019}", "lsquo": "\u{2018}", "rdquo": "\u{201D}", "ldquo": "\u{201C}",
        "hellip": "\u{2026}", "mdash": "\u{2014}", "ndash": "\u{2013}"
    ]

    // MARK: - Tokens
    //
    // The same reading of markup `DuplicateImagePruner` and `HTMLSanitizer`
    // use, so all three agree on where a tag starts and ends.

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

    /// The tag's attributes, the index past its `>`, and whether it ended `/>`.
    private static func readAttributes(
        _ html: String,
        from start: String.Index
    ) -> ([String: String], String.Index, Bool) {
        let end = html.endIndex
        var attributes: [String: String] = [:]
        var i = start
        var slash = false
        while i < end {
            while i < end, html[i].isWhitespace || html[i] == "/" {
                slash = html[i] == "/"
                i = html.index(after: i)
            }
            guard i < end else { break }
            if html[i] == ">" { return (attributes, html.index(after: i), slash) }
            slash = false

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
            if attributes[name] == nil { attributes[name] = value }
            i = afterValue
        }
        return (attributes, end, slash)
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
