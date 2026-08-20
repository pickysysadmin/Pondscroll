//
//  ArticlePlainText.swift
//  Pondscroll
//

import Foundation

/// HTML down to the words, for the model to read.
///
/// The article body is HTML everywhere else in the app because a reader needs
/// images and embeds; a language model needs none of that, and every tag spent
/// on markup is a token not spent on the text. Stripping is also what makes the
/// length pre-check mean something — measuring the markup would refuse articles
/// that fit comfortably.
///
/// Deliberately **not** `NSAttributedString(html:)`. That parser wants the main
/// thread and a WebKit-backed layout pass, which is a great deal of machinery
/// for "remove the angle brackets", and Chunk 6 already established what
/// WebKit costs a test target.
nonisolated enum ArticlePlainText {

    /// The text of an HTML fragment, with block boundaries kept as line breaks.
    ///
    /// Tags never nest inside an attribute value in practice, so a scanner that
    /// tracks quoting inside a tag is enough — this doesn't need a parser and
    /// isn't trying to be one.
    ///
    /// Comments are dropped whole, which is a correctness point rather than a
    /// tidying one. Treating `<!--` as an ordinary tag ends it at the first
    /// `>`, so `<!-- <p>hidden</p> -->` emitted "hidden" and a trailing `-->`
    /// into the text: WebKit renders a comment as nothing, so that is text the
    /// model reads and the reader cannot see by looking at the article.
    static func from(_ html: String) -> String {
        // Script and style go first, whole. Their contents are code, and code
        // contains `<` — `var x = 1 < 2;` reads as the start of a tag to any
        // scanner that treats them as ordinary elements, and swallows the rest
        // of the article looking for the `>` that closes it.
        let markup = removingRawTextElements(in: html)

        var text = ""
        text.reserveCapacity(markup.count)

        var insideTag = false
        var insideComment = false
        // How many `-` have arrived in a row, so the closing `-->` can be
        // recognised without looking ahead. Entering a comment sets it to the
        // two dashes that opened it, which is what makes the empty `<!-->` end
        // where a browser ends it rather than swallowing the article.
        var dashRun = 0
        var quote: Character?
        var tagName = ""
        var isReadingTagName = false

        for character in markup {
            if insideComment {
                if character == "-" {
                    dashRun += 1
                } else if character == ">" && dashRun >= 2 {
                    insideComment = false
                    dashRun = 0
                } else {
                    dashRun = 0
                }
                continue
            }

            if insideTag {
                if let open = quote {
                    if character == open { quote = nil }
                } else if character == "\"" || character == "'" {
                    quote = character
                } else if character == ">" {
                    insideTag = false
                    if Self.breaksLine(tagName.lowercased()) { text.append("\n") }
                } else if isReadingTagName {
                    if character.isWhitespace {
                        isReadingTagName = false
                    } else {
                        tagName.append(character)
                        // The name is how the opener is spotted: `<`, `!`, `-`,
                        // `-` is a comment and nothing else is. Quoting stops
                        // applying at that point — a comment has no attributes,
                        // and an apostrophe inside one is prose.
                        if tagName == "!--" {
                            insideTag = false
                            insideComment = true
                            dashRun = 2
                        }
                    }
                }
                continue
            }

            if character == "<" {
                insideTag = true
                tagName = ""
                isReadingTagName = true
                continue
            }
            text.append(character)
        }

        return collapse(decodingEntities(in: text))
    }

    /// What the model is given for one article: its title, then its text.
    ///
    /// The title is worth its handful of tokens — a summary that has to infer
    /// the subject from the first paragraph is a worse summary — and it's what
    /// the reader is showing at the top of the screen anyway.
    static func forSummary(title: String, html: String) -> String {
        let body = from(html)
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heading.isEmpty else { return body }
        guard !body.isEmpty else { return heading }
        return "\(heading)\n\n\(body)"
    }

    // MARK: - Pieces

    /// Removes `<script>` and `<style>` elements, contents and all.
    ///
    /// An unterminated one takes the remainder of the document with it, which
    /// is what a browser does too — the alternative is rendering someone's
    /// JavaScript as prose.
    private static func removingRawTextElements(in html: String) -> String {
        ["script", "style"].reduce(html) { removingElement($1, from: $0) }
    }

    private static func removingElement(_ name: String, from html: String) -> String {
        var result = ""
        var rest = Substring(html)

        while let open = rest.range(of: "<\(name)", options: .caseInsensitive) {
            // `<scripted>` is not `<script>`. The name has to end where the
            // tag's name ends.
            let boundary = open.upperBound < rest.endIndex ? rest[open.upperBound] : ">"
            guard boundary == ">" || boundary == "/" || boundary.isWhitespace else {
                result += rest[..<open.upperBound]
                rest = rest[open.upperBound...]
                continue
            }

            result += rest[..<open.lowerBound]
            guard let close = rest.range(
                of: "</\(name)",
                options: .caseInsensitive,
                range: open.upperBound..<rest.endIndex
            ), let end = rest[close.upperBound...].firstIndex(of: ">") else {
                return result
            }
            rest = rest[rest.index(after: end)...]
        }

        return result + rest
    }

    /// Tags whose boundary is a break in the text rather than nothing at all.
    /// Without these a run of `</p><p>` welds two sentences into one word.
    private static func breaksLine(_ name: String) -> Bool {
        let bare = name.hasPrefix("/") ? String(name.dropFirst()) : name
        return Self.blockElements.contains(bare)
    }

    private static let blockElements: Set<String> = [
        "p", "div", "br", "li", "ul", "ol", "tr", "td", "th", "table",
        "h1", "h2", "h3", "h4", "h5", "h6",
        "blockquote", "pre", "section", "article", "header", "footer",
        "figure", "figcaption", "hr", "aside", "main", "nav",
    ]

    /// The handful that actually turn up in feed bodies. A full entity table
    /// would be a lot of table for very little text — anything missed survives
    /// as its literal `&…;`, which costs a token and confuses nobody.
    private static let entities: [String: String] = [
        "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'",
        "&nbsp;": " ", "&#39;": "'", "&#8217;": "\u{2019}", "&#8216;": "\u{2018}",
        "&#8220;": "\u{201C}", "&#8221;": "\u{201D}", "&#8212;": "—", "&#8211;": "–",
        "&hellip;": "…", "&mdash;": "—", "&ndash;": "–", "&rsquo;": "\u{2019}",
        "&lsquo;": "\u{2018}", "&ldquo;": "\u{201C}", "&rdquo;": "\u{201D}",
    ]

    private static func decodingEntities(in text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        for (entity, replacement) in entities {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }

    /// Runs of whitespace become one space and blank lines go entirely.
    ///
    /// HTML is indented for people reading source, and every one of those
    /// spaces would otherwise be measured against the budget and sent. Blank
    /// lines go rather than collapsing to one because a `<div><p>` pair emits
    /// two breaks for one boundary — paragraph *separation* is what the model
    /// needs, and one newline carries it.
    ///
    /// **One streaming pass, deliberately.** The obvious spelling of this —
    /// split, map, filter, join — holds three intermediate collections live at
    /// once, and `omittingEmptySubsequences: false` means every newline in the
    /// input materialises a `Substring` of its own. Measured at ~65x the input:
    /// 32 MB of `<p></p>` peaked at 2.1 GB, over jetsam's limit on every
    /// shipping iPhone, and a feed chooses that input. Issue #42 has the
    /// numbers. This spelling allocates the output and nothing else.
    ///
    /// The two flags are what keep it output-identical to the old one:
    /// `lineHasContent` is why a blank line emits no break and why leading
    /// whitespace on a line doesn't become a space, and `pendingSpace` defers a
    /// separator until something arrives that needs separating, which is what
    /// drops trailing whitespace.
    ///
    /// Internal rather than private so `ArticlePlainTextPropertyTests` can hold
    /// it against the spelling it replaced. "Output-identical" is the claim the
    /// rewrite rests on, and a claim nothing checks is a claim that decays.
    static func collapse(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)

        var pendingSpace = false
        var lineHasContent = false

        for character in text {
            if character == "\n" {
                if lineHasContent { out.append("\n") }
                lineHasContent = false
                pendingSpace = false
            } else if character.isWhitespace {
                pendingSpace = lineHasContent
            } else {
                if pendingSpace { out.append(" ") }
                out.append(character)
                pendingSpace = false
                lineHasContent = true
            }
        }

        // The last line's break has nothing after it to separate.
        if out.hasSuffix("\n") { out.removeLast() }
        return out
    }
}
