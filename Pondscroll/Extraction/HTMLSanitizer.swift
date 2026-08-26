//
//  HTMLSanitizer.swift
//  Pondscroll
//

import Foundation

/// The article-body rule the app enforces for itself.
///
/// Three things supply a body to the reader, and until now only two of them
/// filtered it: FreshRSS runs feed content through a SimplePie subclass whose
/// allowed-element list has no `form`, `input` or `style`, and the on-device
/// path runs Mozilla Readability, which strips the same set. The remote
/// extraction services are the third, and they are somebody else's server with
/// somebody else's configuration — a self-hosted Full-Text RSS instance
/// sanitizes as much or as little as its operator set it to. Relying on that is
/// borrowing a security property the app never checked.
///
/// **What this is defending against, and what it isn't.** Content JavaScript is
/// off in the reader (`ArticleWebView.makeConfiguration`), so this is not an
/// anti-XSS pass and doesn't need to survive the mutation-XSS tricks that break
/// hand-written sanitizers — nothing in the body executes. What a body *can*
/// still do is draw: a `<form>` that asks for the FreshRSS password the app
/// only ever asks for in a native `SecureField`, and a `<style>` that hides the
/// reader's own header so the page has the view to itself. That is what comes
/// out here.
///
/// **An allow-list, for the same reason the navigation policy is one.** Naming
/// what may stay covers the tag someone thinks of next; naming what must go
/// covers only what was thought of today.
///
/// **Pure Swift, not an offscreen `WKWebView`.** WebKit's own parser would be
/// the more faithful judge of what the reader will build — but Chunk 6
/// established that a `WKWebView` load never completes in `PondscrollTests`, so
/// a WebKit-based sanitizer would be the one security control in the app with
/// no unit tests at all, and would put a second offscreen document load in
/// front of every extraction. A pass that can be tested exhaustively is worth
/// more here than one that shares the renderer's parser and can't be.
nonisolated enum HTMLSanitizer {

    /// Elements that may stay. Everything an article body is made of, plus the
    /// media elements a feed legitimately embeds — `iframe` included, since
    /// stripping it takes every video embed with it.
    ///
    /// An `iframe` from a host `EmbedPlaceholder` recognises doesn't reach the
    /// reader as a frame at all; it is still on this list because being an
    /// allowed element is what earns it the card, and because a frame from
    /// anywhere else still goes through unchanged.
    private static let allowedElements: Set<String> = [
        // Text and structure.
        "p", "div", "span", "br", "hr", "section", "article", "main",
        "h1", "h2", "h3", "h4", "h5", "h6",
        "blockquote", "pre", "code", "kbd", "samp", "var",
        "em", "strong", "i", "b", "u", "s", "strike", "small",
        "sub", "sup", "mark", "abbr", "cite", "q", "del", "ins", "time", "wbr",
        "ruby", "rt", "rp", "bdi", "bdo",
        // Lists.
        "ul", "ol", "li", "dl", "dt", "dd",
        // Tables.
        "table", "thead", "tbody", "tfoot", "tr", "td", "th",
        "caption", "colgroup", "col",
        // Media, figures and embeds.
        "img", "picture", "source", "figure", "figcaption",
        "video", "audio", "track", "iframe",
        // Links.
        "a"
    ]

    /// Elements whose content is text rather than markup, so the tokenizer has
    /// to skip to the closing tag rather than parse what's between. All four
    /// are dropped whole: a `<style>` is the reader-header-hiding vector this
    /// exists for, and the others have nothing an article body needs.
    private static let rawTextElements: Set<String> = [
        "script", "style", "textarea", "title", "xmp", "noembed", "noframes"
    ]

    /// Void elements, emitted self-closing so a fragment stays well-formed
    /// whatever the source did.
    private static let voidElements: Set<String> = [
        "br", "hr", "img", "wbr", "col", "source", "track"
    ]

    /// Allowed on any element that survives. `class` and `id` are deliberately
    /// *not* here: no author stylesheet reaches the document — `<style>` and
    /// `<link>` are both gone — so they can't style anything of the content's
    /// own, but they can borrow the app's. `ReaderDocument`'s chrome is styled
    /// by `.reader-header`, `.reader-title` and `.reader-byline`, and a body
    /// that names those classes gets the reader's own header styling for
    /// whatever it likes.
    ///
    /// `.reader-embed` is a reader class that does appear in filtered output,
    /// and it does not weaken that: it is written by `EmbedPlaceholder` out of
    /// literals, never copied from the input, and `class` staying off this list
    /// is exactly what keeps a body from spelling it for itself.
    private static let globalAttributes: Set<String> = ["dir", "lang", "title", "role"]

    /// Allowed per element, on top of the global set.
    private static let elementAttributes: [String: Set<String>] = [
        "a": ["href", "hreflang", "type"],
        "img": ["src", "srcset", "sizes", "alt", "width", "height", "loading", "decoding"],
        "source": ["src", "srcset", "sizes", "type", "media", "width", "height"],
        "video": ["src", "poster", "controls", "width", "height", "preload", "loop", "muted", "playsinline"],
        "audio": ["src", "controls", "preload", "loop", "muted"],
        "track": ["src", "kind", "srclang", "label", "default"],
        // `sandbox` is deliberately absent: it is not passed through but
        // *forced*, by `forcedSandbox`, so a body cannot widen it by naming it.
        "iframe": [
            "src", "width", "height", "allow", "allowfullscreen",
            "loading", "referrerpolicy", "frameborder", "scrolling"
        ],
        "td": ["colspan", "rowspan", "headers", "abbr"],
        "th": ["colspan", "rowspan", "headers", "scope", "abbr"],
        "col": ["span"], "colgroup": ["span"],
        "ol": ["start", "reversed", "type"],
        "li": ["value"],
        "time": ["datetime"],
        "del": ["datetime"], "ins": ["datetime"],
        "q": ["cite"], "blockquote": ["cite"]
    ]

    /// The keywords a surviving `iframe`'s forced `sandbox` may name.
    ///
    /// **Every `iframe` is emitted with a `sandbox`, whatever the body said.**
    /// FreshRSS forces `allow-scripts allow-same-origin` onto every frame it
    /// relays — it is upstream SimplePie's own default, so any SimplePie-based
    /// relay does — and an allow-list that named the element's attributes
    /// without naming that one dropped it, leaving this filter's output
    /// strictly more permissive than its input. Re-admitting the attribute
    /// would fix that case and only that case: the premise of this file is that
    /// upstream sanitization is someone else's allow-list, and that applies to
    /// the sandbox exactly as much as to the element list.
    ///
    /// A publisher-supplied `sandbox` is *intersected* with this set rather
    /// than replaced by it, so a body that asked for a tighter frame than the
    /// app's own floor keeps it — `sandbox=""`, the maximal restriction, stays
    /// maximal. The result is never looser than either input.
    ///
    /// `allow-same-origin` and nothing else: the frame keeps its own origin, so
    /// an ordinary embed still reaches its own cookies and storage, while the
    /// sandboxed-navigation flag closes `target="_blank"` and top-frame
    /// navigation out of a subframe — the two capabilities the navigation
    /// policy still hands a subframe (`ArticleWebView.route`). `allow-scripts`
    /// is withheld: content JavaScript is off in the reader anyway, so the
    /// frame loses nothing it had, and the flag would be the one keyword that
    /// makes `allow-same-origin` an escape hatch rather than a convenience.
    private static let allowedSandboxTokens: Set<String> = ["allow-same-origin"]

    /// Attributes carrying a URL, which get the scheme check rather than being
    /// passed through on the strength of their name.
    private static let urlAttributes: Set<String> = ["href", "src", "poster", "cite"]

    /// The only schemes an article body may name. `data:` is absent on purpose:
    /// a `data:text/html` frame is a document of the attacker's writing loaded
    /// inside a view with no address bar.
    private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    /// Filters a body fragment down to the allow-list.
    ///
    /// A disallowed element is dropped as a *tag* while its children carry on
    /// through the filter — the phishing form's `<input>`s are gone by the same
    /// rule, so what's left of it is the text it was wrapped around, rendered
    /// as the prose it actually is. Skipping whole subtrees instead would mean
    /// tracking nesting through markup that is under no obligation to balance.
    ///
    /// **Walks the string, and never copies it.** The obvious spelling of this
    /// scanner takes `Array(html)` so it can index with an `Int` — and a
    /// `Character` is 16 bytes, so that array alone is 16x the input, measured
    /// flat at 128 MB for 8 MB in and 384 MB for 24 MB. The input is the body
    /// an extraction service or an article page returned, which nothing on this
    /// path bounds and a publisher chooses the size of — the same shape as #42,
    /// on the one body source #42's cap does not reach. A `String.Index` walk
    /// compares the same `Character`s in the same order and allocates only the
    /// output.
    static func sanitize(_ html: String) -> String {
        var out = ""
        out.reserveCapacity(html.count)
        let end = html.endIndex
        var i = html.startIndex
        // How many `<iframe>` openers left as an `EmbedPlaceholder` card, so
        // that many `</iframe>`s can be dropped rather than emitted after a
        // frame that is no longer there. The only state the walk carries, and
        // it is a count rather than a flag because the input is under no
        // obligation to balance its frames.
        var replacedEmbeds = 0

        while i < end {
            guard html[i] == "<" else {
                out.append(html[i])
                i = html.index(after: i)
                continue
            }
            let afterAngle = html.index(after: i)
            let next = afterAngle < end ? html[afterAngle] : " "
            if next == "!" {
                i = skipBogusMarkup(html, from: i)
            } else if next == "?" {
                i = skipTo(">", in: html, from: afterAngle)
            } else if next == "/" {
                i = emitCloseTag(html, from: i, into: &out, replacedEmbeds: &replacedEmbeds)
            } else if next.isLetter {
                i = emitOpenTag(html, from: i, into: &out, replacedEmbeds: &replacedEmbeds)
            } else {
                // A `<` that starts nothing is text, and it has to leave as
                // text — passing it through raw would let the renderer's own
                // parser find a tag the tokenizer decided wasn't one.
                out.append("&lt;")
                i = afterAngle
            }
        }
        return out
    }

    // MARK: - Tokens

    /// Comments, doctypes and CDATA sections, all dropped. A comment ends at
    /// `-->` and everything else at the first `>`.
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

    private static func emitCloseTag(
        _ html: String,
        from start: String.Index,
        into out: inout String,
        replacedEmbeds: inout Int
    ) -> String.Index {
        let (name, after) = readName(html, from: offset(start, by: 2, in: html))
        let end = skipTo(">", in: html, from: after)
        // The opener became a card, so its closer has nothing to close.
        if name == "iframe", replacedEmbeds > 0 {
            replacedEmbeds -= 1
            return end
        }
        if allowedElements.contains(name), !voidElements.contains(name) {
            out.append("</\(name)>")
        }
        return end
    }

    private static func emitOpenTag(
        _ html: String,
        from start: String.Index,
        into out: inout String,
        replacedEmbeds: inout Int
    ) -> String.Index {
        let (name, afterName) = readName(html, from: html.index(after: start))
        let (attributes, afterAttributes) = readAttributes(html, from: afterName)

        // A raw-text element's content is CSS or script text, not markup, so
        // the tokenizer has to run to the closing tag itself — treating what's
        // inside as elements is how a sanitizer ends up unwrapping a `<style>`
        // block into the document as prose.
        if rawTextElements.contains(name) {
            return skipRawText(named: name, in: html, from: afterAttributes)
        }
        guard allowedElements.contains(name) else { return afterAttributes }

        // An embed this app knows cannot play leaves as a card that opens it in
        // the browser, in place of the provider's own "enable JavaScript" error
        // card. Recognition runs on the decoded URL — what the renderer will
        // navigate to — while the card links to the source text; `src` still has
        // to clear the scheme allow-list first, because what comes back is an
        // `href` and this file is where that rule lives.
        if name == "iframe",
           let src = attributes.first(where: { $0.name == "src" })?.value,
           isAllowedURL(src),
           let card = EmbedPlaceholder.markup(href: src, resolved: decodedEntities(in: src)) {
            out.append(card)
            replacedEmbeds += 1
            return afterAttributes
        }

        out.append("<\(name)")
        for attribute in attributes {
            guard let value = keptValue(of: attribute, on: name) else { continue }
            out.append(" \(attribute.name)")
            if let value { out.append("=\"\(escapedAttribute(value))\"") }
        }
        if name == "iframe" {
            out.append(" sandbox=\"\(forcedSandbox(given: attributes))\"")
        }
        out.append(voidElements.contains(name) ? " />" : ">")
        return afterAttributes
    }

    /// The `sandbox` value a surviving `iframe` is emitted with: this file's
    /// own floor, narrowed by whatever the body asked for.
    ///
    /// A bare `sandbox` — and an empty one — is every restriction at once and
    /// survives as the empty value it is. An absent one gets the floor.
    private static func forcedSandbox(given attributes: [Attribute]) -> String {
        guard let supplied = attributes.first(where: { $0.name == "sandbox" }) else {
            return allowedSandboxTokens.sorted().joined(separator: " ")
        }
        guard let value = supplied.value else { return "" }
        let asked = value.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return allowedSandboxTokens.intersection(asked).sorted().joined(separator: " ")
    }

    /// Runs to this element's own closing tag, so the text between is dropped
    /// with it rather than reinterpreted.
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

    // MARK: - Attributes

    private struct Attribute {
        let name: String
        /// Nil for a bare attribute — `controls`, `allowfullscreen` — which is
        /// re-emitted without a value rather than as an empty one.
        let value: String?
    }

    /// Nil when the attribute is dropped; a value (itself optionally nil, for
    /// the bare form) when it stays.
    private static func keptValue(of attribute: Attribute, on element: String) -> String?? {
        let name = attribute.name
        // Event handlers are dead with content JavaScript off, and they still
        // don't belong in an article body.
        guard !name.hasPrefix("on") else { return nil }
        guard globalAttributes.contains(name)
            || (elementAttributes[element]?.contains(name) ?? false)
        else { return nil }

        guard let value = attribute.value else { return .some(nil) }
        if name == "srcset" {
            let cleaned = sanitizedSrcset(value)
            return cleaned.isEmpty ? nil : .some(cleaned)
        }
        if urlAttributes.contains(name) {
            return isAllowedURL(value) ? .some(value) : nil
        }
        return .some(value)
    }

    /// A `srcset` is a list of URL-plus-descriptor, and one bad entry shouldn't
    /// cost the rest — each candidate is checked on its own and the survivors
    /// are re-joined.
    ///
    /// **A comma inside the URL is not a separator**, which is why this follows
    /// the attribute's own grammar rather than splitting on every comma. A URL
    /// may hold commas — CDN transform segments (`/w_800,h_600/photo.jpg`)
    /// routinely do — and splitting on all of them turned one good candidate
    /// into two broken ones.
    ///
    /// The grammar: a candidate's URL is a run of non-whitespace, and a comma
    /// ends the candidate only where it *terminates* that run. Otherwise the
    /// descriptor follows and runs to the comma that starts the next candidate.
    private static func sanitizedSrcset(_ value: String) -> String {
        var kept: [String] = []
        let end = value.endIndex
        var i = value.startIndex

        while i < end {
            // Leading whitespace, and any empty candidate a stray comma left.
            while i < end, value[i].isWhitespace || value[i] == "," { i = value.index(after: i) }
            guard i < end else { break }

            let urlStart = i
            while i < end, !value[i].isWhitespace { i = value.index(after: i) }
            var url = String(value[urlStart..<i])

            var descriptor = ""
            if url.hasSuffix(",") {
                // The comma ended the run, so this candidate carries no
                // descriptor and the next one starts after it.
                while url.hasSuffix(",") { url.removeLast() }
            } else {
                let descriptorStart = i
                while i < end, value[i] != "," { i = value.index(after: i) }
                descriptor = value[descriptorStart..<i]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if i < end { i = value.index(after: i) }
            }

            guard !url.isEmpty, isAllowedURL(url) else { continue }
            kept.append(descriptor.isEmpty ? url : "\(url) \(descriptor)")
        }
        return kept.joined(separator: ", ")
    }

    /// A relative URL is fine — it resolves against the article's own base. An
    /// absolute one has to name a scheme this app will carry.
    ///
    /// The check runs on a *decoded* value: `java&#115;cript:` is `javascript:`
    /// by the time the renderer reads it, and a scheme test against the raw
    /// text would wave it through. Whitespace and control characters come out
    /// too, since the URL parser ignores them and an attacker can use them to
    /// break up the word.
    private static func isAllowedURL(_ value: String) -> Bool {
        let decoded = decodedEntities(in: value)
            .unicodeScalars
            .filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0.value > 0x1F && $0.value != 0x7F }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
            .lowercased()

        // No colon before the first path, query or fragment character means
        // there is no scheme, which means the URL is relative.
        guard let colon = decoded.firstIndex(of: ":") else { return true }
        let separators: Set<Character> = ["/", "?", "#"]
        if decoded[..<colon].contains(where: { separators.contains($0) }) { return true }
        return allowedSchemes.contains(String(decoded[..<colon]))
    }

    /// Enough of the entity table to keep a scheme from hiding in it: the
    /// numeric forms, and the named ones that spell a character a scheme needs.
    ///
    /// **A numeric reference is scanned, not searched for a `;`.** WHATWG's
    /// *numeric character reference end state* decodes `&#58` and `&#0000000058`
    /// alike -- the terminating semicolon is a parse error, not a requirement,
    /// and there is no digit limit. The "consumed as part of an attribute"
    /// exception that would excuse a stricter reading belongs to the *named
    /// character reference state* and doesn't reach the numeric forms at all.
    /// A decoder narrower than the parser it defends against is a bypass
    /// waiting for the next scheme added to `allowedSchemes`.
    private static func decodedEntities(in value: String) -> String {
        guard value.contains("&") else { return value }
        var out = ""
        let end = value.endIndex
        var i = value.startIndex

        while i < end {
            guard value[i] == "&" else {
                out.append(value[i])
                i = value.index(after: i)
                continue
            }

            var cursor = value.index(after: i)
            if cursor < end, value[cursor] == "#" {
                cursor = value.index(after: cursor)
                var radix = 10
                if cursor < end, value[cursor] == "x" || value[cursor] == "X" {
                    radix = 16
                    cursor = value.index(after: cursor)
                }
                let digitStart = cursor
                while cursor < end, value[cursor].isHexDigit,
                      radix == 16 || value[cursor].isNumber {
                    cursor = value.index(after: cursor)
                }
                if digitStart < cursor,
                   let scalar = scalar(String(value[digitStart..<cursor]), radix: radix) {
                    out.append(scalar)
                    // An unterminated reference ends at its last digit; a
                    // terminated one swallows its `;`.
                    i = (cursor < end && value[cursor] == ";") ? value.index(after: cursor) : cursor
                    continue
                }
            } else if let semicolon = index(of: ";", in: value, from: i, within: 12),
                      let named = namedEntities[String(value[value.index(after: i)..<semicolon]).lowercased()] {
                out.append(named)
                i = value.index(after: semicolon)
                continue
            }

            out.append(value[i])
            i = value.index(after: i)
        }
        return out
    }

    private static let namedEntities: [String: Character] = [
        "colon": ":", "tab": "\t", "newline": "\n", "amp": "&", "sol": "/", "quot": "\""
    ]

    private static func scalar(_ digits: String, radix: Int) -> Character? {
        guard let code = UInt32(digits, radix: radix), let scalar = Unicode.Scalar(code) else {
            return nil
        }
        return Character(scalar)
    }

    // MARK: - Scanning

    /// Reads a tag or attribute name, lowercased so every comparison after this
    /// is against one spelling.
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

    /// Reads to the end of the tag, returning the attributes and the index just
    /// past the closing `>`.
    private static func readAttributes(
        _ html: String,
        from start: String.Index
    ) -> ([Attribute], String.Index) {
        let end = html.endIndex
        var attributes: [Attribute] = []
        var i = start
        while i < end {
            while i < end, html[i].isWhitespace || html[i] == "/" { i = html.index(after: i) }
            guard i < end else { break }
            if html[i] == ">" { return (attributes, html.index(after: i)) }

            let (name, afterName) = readName(html, from: i)
            guard !name.isEmpty else {
                // Not a name and not a terminator — a stray character inside a
                // tag. Step over it rather than spinning on it.
                i = html.index(after: i)
                continue
            }
            i = afterName
            while i < end, html[i].isWhitespace { i = html.index(after: i) }
            guard i < end, html[i] == "=" else {
                attributes.append(Attribute(name: name, value: nil))
                continue
            }
            i = html.index(after: i)
            while i < end, html[i].isWhitespace { i = html.index(after: i) }
            let (value, afterValue) = readValue(html, from: i)
            attributes.append(Attribute(name: name, value: value))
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

    /// The index just past the first `character` at or after `start`, or the
    /// end of the string when there is none.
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

    /// The index of `character` within `limit` characters after `start`, or nil.
    private static func index(
        of character: Character,
        in html: String,
        from start: String.Index,
        within limit: Int
    ) -> String.Index? {
        let end = html.endIndex
        guard start < end else { return nil }
        var i = html.index(after: start)
        var remaining = limit - 1
        while i < end, remaining > 0 {
            if html[i] == character { return i }
            i = html.index(after: i)
            remaining -= 1
        }
        return nil
    }

    /// Case-insensitive literal match at `index`.
    private static func matches(_ text: String, in html: String, at index: String.Index) -> Bool {
        let end = html.endIndex
        var i = index
        for character in text {
            guard i < end, html[i].lowercased() == character.lowercased() else { return false }
            i = html.index(after: i)
        }
        return true
    }

    /// `index(_:offsetBy:)` that stops at the end rather than trapping past it.
    private static func offset(_ index: String.Index, by distance: Int, in html: String) -> String.Index {
        html.index(index, offsetBy: distance, limitedBy: html.endIndex) ?? html.endIndex
    }

    /// Only the two characters that could end the attribute or start a tag. `&`
    /// is left alone deliberately: the value arrives already entity-encoded, and
    /// escaping it again would turn `&amp;` in a URL into a literal `&amp;`.
    private static func escapedAttribute(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }
}
