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
    private static let globalAttributes: Set<String> = ["dir", "lang", "title", "role"]

    /// Allowed per element, on top of the global set.
    private static let elementAttributes: [String: Set<String>] = [
        "a": ["href", "hreflang", "type"],
        "img": ["src", "srcset", "sizes", "alt", "width", "height", "loading", "decoding"],
        "source": ["src", "srcset", "sizes", "type", "media", "width", "height"],
        "video": ["src", "poster", "controls", "width", "height", "preload", "loop", "muted", "playsinline"],
        "audio": ["src", "controls", "preload", "loop", "muted"],
        "track": ["src", "kind", "srclang", "label", "default"],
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
    static func sanitize(_ html: String) -> String {
        var out = ""
        out.reserveCapacity(html.count)
        let source = Array(html)
        var i = 0

        while i < source.count {
            guard source[i] == "<" else {
                out.append(source[i])
                i += 1
                continue
            }
            let next = i + 1 < source.count ? source[i + 1] : " "
            if next == "!" {
                i = skipBogusMarkup(source, from: i)
            } else if next == "?" {
                i = skipTo(">", in: source, from: i + 1)
            } else if next == "/" {
                i = emitCloseTag(source, from: i, into: &out)
            } else if next.isLetter {
                i = emitOpenTag(source, from: i, into: &out)
            } else {
                // A `<` that starts nothing is text, and it has to leave as
                // text — passing it through raw would let the renderer's own
                // parser find a tag the tokenizer decided wasn't one.
                out.append("&lt;")
                i += 1
            }
        }
        return out
    }

    // MARK: - Tokens

    /// Comments, doctypes and CDATA sections, all dropped. A comment ends at
    /// `-->` and everything else at the first `>`.
    private static func skipBogusMarkup(_ source: [Character], from start: Int) -> Int {
        if matches("<!--", in: source, at: start) {
            var i = start + 4
            while i < source.count {
                if source[i] == "-", matches("-->", in: source, at: i) { return i + 3 }
                i += 1
            }
            return source.count
        }
        return skipTo(">", in: source, from: start + 2)
    }

    private static func emitCloseTag(
        _ source: [Character],
        from start: Int,
        into out: inout String
    ) -> Int {
        let (name, after) = readName(source, from: start + 2)
        let end = skipTo(">", in: source, from: after)
        if allowedElements.contains(name), !voidElements.contains(name) {
            out.append("</\(name)>")
        }
        return end
    }

    private static func emitOpenTag(
        _ source: [Character],
        from start: Int,
        into out: inout String
    ) -> Int {
        let (name, afterName) = readName(source, from: start + 1)
        let (attributes, afterAttributes) = readAttributes(source, from: afterName)

        // A raw-text element's content is CSS or script text, not markup, so
        // the tokenizer has to run to the closing tag itself — treating what's
        // inside as elements is how a sanitizer ends up unwrapping a `<style>`
        // block into the document as prose.
        if rawTextElements.contains(name) {
            return skipRawText(named: name, in: source, from: afterAttributes)
        }
        guard allowedElements.contains(name) else { return afterAttributes }

        out.append("<\(name)")
        for attribute in attributes {
            guard let value = keptValue(of: attribute, on: name) else { continue }
            out.append(" \(attribute.name)")
            if let value { out.append("=\"\(escapedAttribute(value))\"") }
        }
        out.append(voidElements.contains(name) ? " />" : ">")
        return afterAttributes
    }

    /// Runs to this element's own closing tag, so the text between is dropped
    /// with it rather than reinterpreted.
    private static func skipRawText(
        named name: String,
        in source: [Character],
        from start: Int
    ) -> Int {
        var i = start
        while i < source.count {
            if source[i] == "<", matches("</\(name)", in: source, at: i) {
                return skipTo(">", in: source, from: i + 2)
            }
            i += 1
        }
        return source.count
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

    /// A `srcset` is a comma-separated list of URL-plus-descriptor, and one bad
    /// entry shouldn't cost the rest — each candidate is checked on its own and
    /// the survivors are re-joined.
    private static func sanitizedSrcset(_ value: String) -> String {
        value
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { candidate in
                guard let url = candidate.split(separator: " ").first else { return false }
                return isAllowedURL(String(url))
            }
            .joined(separator: ", ")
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
    private static func decodedEntities(in value: String) -> String {
        guard value.contains("&") else { return value }
        var out = ""
        let source = Array(value)
        var i = 0
        while i < source.count {
            guard source[i] == "&", let semicolon = index(of: ";", in: source, from: i, within: 12) else {
                out.append(source[i])
                i += 1
                continue
            }
            let body = String(source[(i + 1)..<semicolon]).lowercased()
            if body.hasPrefix("#x"), let scalar = scalar(String(body.dropFirst(2)), radix: 16) {
                out.append(scalar)
            } else if body.hasPrefix("#"), let scalar = scalar(String(body.dropFirst()), radix: 10) {
                out.append(scalar)
            } else if let named = namedEntities[body] {
                out.append(named)
            } else {
                out.append(source[i])
                i += 1
                continue
            }
            i = semicolon + 1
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
    private static func readName(_ source: [Character], from start: Int) -> (String, Int) {
        var i = start
        var name = ""
        while i < source.count {
            let c = source[i]
            guard c.isLetter || c.isNumber || c == "-" || c == "_" || c == ":" else { break }
            name.append(c)
            i += 1
        }
        return (name.lowercased(), i)
    }

    /// Reads to the end of the tag, returning the attributes and the index just
    /// past the closing `>`.
    private static func readAttributes(
        _ source: [Character],
        from start: Int
    ) -> ([Attribute], Int) {
        var attributes: [Attribute] = []
        var i = start
        while i < source.count {
            while i < source.count, source[i].isWhitespace || source[i] == "/" { i += 1 }
            guard i < source.count else { break }
            if source[i] == ">" { return (attributes, i + 1) }

            let (name, afterName) = readName(source, from: i)
            guard !name.isEmpty else {
                // Not a name and not a terminator — a stray character inside a
                // tag. Step over it rather than spinning on it.
                i += 1
                continue
            }
            i = afterName
            while i < source.count, source[i].isWhitespace { i += 1 }
            guard i < source.count, source[i] == "=" else {
                attributes.append(Attribute(name: name, value: nil))
                continue
            }
            i += 1
            while i < source.count, source[i].isWhitespace { i += 1 }
            let (value, afterValue) = readValue(source, from: i)
            attributes.append(Attribute(name: name, value: value))
            i = afterValue
        }
        return (attributes, source.count)
    }

    private static func readValue(_ source: [Character], from start: Int) -> (String, Int) {
        guard start < source.count else { return ("", start) }
        let quote = source[start]
        var i = start
        var value = ""
        if quote == "\"" || quote == "'" {
            i += 1
            while i < source.count, source[i] != quote {
                value.append(source[i])
                i += 1
            }
            return (value, min(i + 1, source.count))
        }
        while i < source.count, !source[i].isWhitespace, source[i] != ">" {
            value.append(source[i])
            i += 1
        }
        return (value, i)
    }

    private static func skipTo(_ character: Character, in source: [Character], from start: Int) -> Int {
        var i = start
        while i < source.count {
            if source[i] == character { return i + 1 }
            i += 1
        }
        return source.count
    }

    private static func index(
        of character: Character,
        in source: [Character],
        from start: Int,
        within limit: Int
    ) -> Int? {
        var i = start + 1
        let end = min(source.count, start + limit)
        while i < end {
            if source[i] == character { return i }
            i += 1
        }
        return nil
    }

    private static func matches(_ text: String, in source: [Character], at index: Int) -> Bool {
        let characters = Array(text)
        guard index + characters.count <= source.count else { return false }
        for (offset, character) in characters.enumerated() where
            source[index + offset].lowercased() != character.lowercased() {
            return false
        }
        return true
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
