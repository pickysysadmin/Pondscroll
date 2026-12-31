//
//  EmbedPlaceholder.swift
//  Pondscroll
//

import Foundation

/// The card that stands in for an `<iframe>`, which is every `<iframe>`.
///
/// **Why there is anything to stand in for.** Content JavaScript is off for
/// every frame in the document (`ArticleWebView.makeConfiguration`), so no
/// script-driven embed can run. What the reader used to do was load the embed
/// anyway, so a YouTube frame drew the provider's own black error card —
/// "enable JavaScript if it is disabled in your browser" — in the middle of the
/// article, with a dead link inside it, since the sandbox the frame carried
/// granted neither `allow-popups` nor top-frame navigation. That is worse than
/// either playing the video or leaving it out: it reads as a broken app, and it
/// strands the reader away from content the article is actively pointing at.
/// (#67, split out of #66.)
///
/// **Every frame, not only the ones on the table.** This started as a
/// known-host list, on the reasoning that a script wearing an `<iframe>` can't
/// be told from a static one by looking at the markup, so replacing every frame
/// would take the rare genuinely-static embed with it. That reasoning weighed
/// rendering against a list to maintain and left out the thing that turned out
/// to matter most: **a frame that loads hands the reader's IP address to
/// whoever it points at**, before the reader has done anything but open the
/// article, in exchange for a box that could never work. Nothing in a header or
/// an attribute prevents that — only not making the request does. So no frame
/// is emitted at all, and the table below survives for one narrower job: giving
/// the embeds it recognises a real name and verb instead of a bare hostname.
///
/// A frame with no host to name — no `src`, a relative one, or a scheme the
/// filter refuses — is dropped outright rather than carded. There is nothing
/// for the reader to open, and #46's payload is exactly that shape: a hidden
/// `<iframe name="sink">` whose only purpose was to be a form's target.
///
/// **No thumbnail, and no request made on the reader's behalf.** YouTube's
/// poster URL is derivable from the video id with no API call, which makes it
/// tempting; it is still a third-party fetch the reader did not ask for, sent
/// from the reader's address the moment an article is scrolled past — the exact
/// disclosure the paragraph above is about, reintroduced for a picture. The
/// provider's name is enough to say what the card leads to.
///
/// **The card opens the page, not the player.** An embed `src` is a back door
/// rather than an address: `youtube-nocookie.com/embed/<id>` is written to be
/// loaded inside a frame on a page that vouches for it, and asking for it
/// directly gets "Video player configuration error — Error 153", because
/// there is no embedding site for YouTube to check. Twitch's player tells the
/// same story about its `parent` parameter, and Dailymotion's and Mixcloud's
/// are shells that mean something only to the script that was meant to drive
/// them. So the card links to the public page the embed stands for —
/// `youtube.com/watch?v=<id>` — which plays, carries a title and a
/// description around it, and on iOS is a universal link the provider's own app
/// answers. `canonicalURL(for:)` says which embeds can be translated and which
/// keep their `src`. (#68.)
///
/// **What this does not cover.** Body `<img>`s still load from wherever the
/// article points them, and still carry the reader's address there. That is the
/// article's own content rather than a frame that cannot render, and it is left
/// alone deliberately: the referrer and hotlinking controls that would touch it
/// are the ones that break images on the sites that check them.
///
/// **Where this sits.** `HTMLSanitizer` is the only thing in the app that parses
/// the body, so this has to be called from there — but the sanitizer is a
/// filter, and a table of media companies is not filtering. The markup lives
/// here, the CSS that draws it lives with all the other reader CSS in
/// `ReaderDocument`, and the sanitizer only asks what this `src` should become.
nonisolated enum EmbedPlaceholder {

    /// What the embed would have played, which is all the card needs to know to
    /// choose its verb and its glyph.
    enum Medium {
        case video
        case audio

        /// The verb, completed by the provider's name.
        var verb: String {
            switch self {
            case .video: "Watch on"
            case .audio: "Listen on"
            }
        }

        /// U+FE0E on the triangle forces text presentation: bare U+25B6 renders
        /// as a full-colour emoji on Apple platforms, which would put the one
        /// saturated object on the page inside a card that is meant to be quiet.
        var glyph: String {
            switch self {
            case .video: "\u{25B6}\u{FE0E}"
            case .audio: "\u{266A}"
            }
        }
    }

    struct Provider: Equatable {
        let name: String
        let medium: Medium

        static func == (lhs: Provider, rhs: Provider) -> Bool { lhs.name == rhs.name }
    }

    /// Registrable domains whose `<iframe>`s are players, keyed by the last two
    /// labels of the host so one entry covers every subdomain a provider uses —
    /// `player.vimeo.com`, `open.spotify.com`, `w.soundcloud.com` and
    /// `geo.dailymotion.com` are all the same provider wearing a different
    /// front end.
    ///
    /// **Two labels is safe here because the table is an allow-list.** The
    /// usual objection to naive suffix matching is `example.co.uk`, and it
    /// doesn't bite: a lookalike has to *equal* an entry, so
    /// `youtube.com.attacker.example` reduces to `attacker.example` and
    /// `evil-youtube.com` to itself. Neither is in the table, so neither gets a
    /// card with someone else's name on it.
    private static let providers: [String: Provider] = [
        // Video.
        "youtube.com": Provider(name: "YouTube", medium: .video),
        "youtube-nocookie.com": Provider(name: "YouTube", medium: .video),
        "youtu.be": Provider(name: "YouTube", medium: .video),
        "vimeo.com": Provider(name: "Vimeo", medium: .video),
        "dailymotion.com": Provider(name: "Dailymotion", medium: .video),
        "dai.ly": Provider(name: "Dailymotion", medium: .video),
        "twitch.tv": Provider(name: "Twitch", medium: .video),
        "streamable.com": Provider(name: "Streamable", medium: .video),
        "loom.com": Provider(name: "Loom", medium: .video),
        "wistia.com": Provider(name: "Wistia", medium: .video),
        "wistia.net": Provider(name: "Wistia", medium: .video),
        "ted.com": Provider(name: "TED", medium: .video),
        "odysee.com": Provider(name: "Odysee", medium: .video),
        "rumble.com": Provider(name: "Rumble", medium: .video),
        "brightcove.net": Provider(name: "Brightcove", medium: .video),
        // Audio.
        "spotify.com": Provider(name: "Spotify", medium: .audio),
        "soundcloud.com": Provider(name: "SoundCloud", medium: .audio),
        "bandcamp.com": Provider(name: "Bandcamp", medium: .audio),
        "mixcloud.com": Provider(name: "Mixcloud", medium: .audio),
        "anchor.fm": Provider(name: "Anchor", medium: .audio),
        "simplecast.com": Provider(name: "Simplecast", medium: .audio),
        "megaphone.fm": Provider(name: "Megaphone", medium: .audio),
        "libsyn.com": Provider(name: "Libsyn", medium: .audio),
        "audioboom.com": Provider(name: "Audioboom", medium: .audio),
        "pca.st": Provider(name: "Pocket Casts", medium: .audio)
    ]

    /// The card's markup, or nil when the URL names no host and the frame
    /// should simply be dropped.
    ///
    /// **Two spellings of the same URL, and they do different jobs.** `href` is
    /// the `src` exactly as the body wrote it, which is what the card links to —
    /// re-emitting the source text is what keeps `&amp;` in a query string from
    /// being handed back as a bare `&`. `resolved` is that URL with entity
    /// references decoded, which is what WebKit will actually navigate to, and
    /// therefore the only spelling it is safe to *read* from: matching the raw
    /// text would let `https://youtube.com&#46;attacker.example/x` wear
    /// YouTube's name, and would print a hostname the tap doesn't go to.
    ///
    /// The link needs no target, no `rel` and no scheme check of its own. A tap
    /// on it arrives at `ArticleWebView.route` as `.linkActivated` on the main
    /// frame, which is the same path the header's own headline link takes out to
    /// the browser, and `policy` refuses anything that isn't `http`/`https`
    /// before the system opener sees it.
    static func markup(href: String, resolved: String) -> String? {
        guard let host = host(of: resolved) else { return nil }
        // The third spelling, and the one the tap actually uses when it exists:
        // the public page this embed stands for, built from a literal host and
        // fragments that had to clear `isSafeToken` first. It is derived from
        // `resolved` like the provider name is, so the two can never disagree.
        let target = canonicalURL(for: resolved).map(escapedCanonical) ?? escapedAttribute(href)
        let link = "<a class=\"reader-embed\" href=\"\(target)\">"
        let arrow = "<span class=\"reader-embed-arrow\" aria-hidden=\"true\">\u{2197}</span></a>"

        // A recognised player gets a verb and a glyph that mean something.
        if let provider = providers[registrableDomain(of: host)] {
            return link
                + "<span class=\"reader-embed-glyph\" aria-hidden=\"true\">\(provider.medium.glyph)</span>"
                + "<span class=\"reader-embed-label\">\(provider.medium.verb) \(provider.name)</span>"
                + arrow
        }
        // Anything else is named by its host and nothing more. **No glyph
        // here on purpose:** the triangle and the note say what will happen
        // when the card is tapped, and for a frame the app has never seen,
        // nothing honest can be said beyond where it goes.
        return link
            + "<span class=\"reader-embed-label\">Open embed on \(escapedText(displayHost(host)))</span>"
            + arrow
    }

    /// The provider a URL belongs to, or nil for a host that isn't on the table.
    ///
    /// Kept as its own entry point because "is this a known player" is a
    /// question worth asking on its own, and worth testing without a card
    /// around the answer.
    static func provider(for url: String) -> Provider? {
        guard let host = host(of: url) else { return nil }
        return providers[registrableDomain(of: host)]
    }

    // MARK: - The page an embed stands for

    /// The public page this embed `src` is the player for, or nil when the
    /// `src` is already the best thing to hand a browser.
    ///
    /// **Why a translation and not the `src`.** See the note at the top of the
    /// file: an embed URL is addressed to a frame on a page that vouches for
    /// it, and several providers refuse outright when opened on their own —
    /// YouTube with "Video player configuration error", Twitch because the
    /// `parent` it was given names a page the reader is not on. Even where the
    /// player does load, the public page is the better destination: it has the
    /// title and the description around it, and it is the URL the provider
    /// claims as a universal link, so on iOS the tap lands in their app.
    ///
    /// **What is safe to build a URL out of.** Everything returned here is a
    /// literal `https://` host with fragments spliced in, and every fragment
    /// has cleared `isSafeToken` first — so a canonical URL cannot carry a
    /// scheme, a host, a credential or a quote in from the feed, and a `src`
    /// that would need one is simply not translated. The URL is read from
    /// `resolved`, the same spelling the provider's name is read from, which is
    /// what keeps the card from printing one destination and opening another.
    ///
    /// **Which embeds are left alone, and why that is not an oversight.**
    /// Wistia, Brightcove, Megaphone, Libsyn and Simplecast front white-label
    /// players whose embed page *is* the page — there is no public listing
    /// behind them to open, and the player loads perfectly well on its own.
    /// Bandcamp's `EmbeddedPlayer/album=<id>` and Rumble's `/embed/<id>` name
    /// the work by an internal id the public URL does not contain, so resolving
    /// one would take a request made on the reader's behalf, which is the thing
    /// this file exists to avoid. Odysee writes the claim two ways that cannot
    /// be told apart from the markup. Those keep their `src`, which is no worse
    /// than before and still honest about where the tap goes. (#68.)
    static func canonicalURL(for url: String) -> String? {
        guard let components = URLComponents(string: url),
              let host = host(of: url)
        else { return nil }
        // `path` is the decoded path split on `/`, so an id that had to be
        // percent-encoded to survive a path segment comes apart here and fails
        // `isSafeToken` rather than being spliced back in as a separator.
        let path = components.path.split(separator: "/").map(String.init)
        let query = queryValues(of: components)

        switch registrableDomain(of: host) {
        case "youtube.com", "youtube-nocookie.com": return youTube(path: path, query: query)
        case "vimeo.com": return vimeo(path: path, query: query)
        case "dailymotion.com": return dailymotion(path: path, query: query)
        case "twitch.tv": return twitch(query: query)
        case "streamable.com": return streamable(path: path)
        case "loom.com": return loom(path: path)
        case "ted.com": return ted(path: path)
        case "spotify.com": return spotify(path: path)
        case "soundcloud.com": return soundCloud(query: query)
        case "mixcloud.com": return mixcloud(query: query)
        case "anchor.fm": return anchor(path: path)
        case "audioboom.com": return audioboom(path: path)
        default: return nil
        }
    }

    /// `/embed/<id>` is what every current player writes; `/v/<id>` is the
    /// Flash-era spelling that still turns up in older posts. A playlist takes
    /// the reserved id `videoseries` and names the list in the query.
    ///
    /// `start` is carried across as `t` because it is the one parameter that
    /// changes what the reader sees — the article pointed at a moment, not just
    /// at a video. `rel`, `showinfo` and the rest only ever configured a player
    /// that is not being drawn.
    private static func youTube(path: [String], query: [String: String]) -> String? {
        guard path.count >= 2, path[0] == "embed" || path[0] == "v" else { return nil }
        if path[1] == "videoseries" {
            guard let list = query["list"], isSafeToken(list) else { return nil }
            return "https://www.youtube.com/playlist?list=\(list)"
        }
        guard isSafeToken(path[1]) else { return nil }
        var url = "https://www.youtube.com/watch?v=\(path[1])"
        if let start = query["start"], !start.isEmpty, start.allSatisfy(\.isASCII),
           start.allSatisfy(\.isNumber) {
            url += "&t=\(start)"
        }
        return url
    }

    /// `player.vimeo.com/video/<id>`, and for an unlisted video the `h` that
    /// authorises it. Dropping that hash would hand the reader a page that is a
    /// 404 for everyone but the uploader, so it becomes the second path
    /// segment, which is how Vimeo spells an unlisted link.
    private static func vimeo(path: [String], query: [String: String]) -> String? {
        guard path.count >= 2, path[0] == "video", isSafeToken(path[1]) else { return nil }
        if let hash = query["h"], isSafeToken(hash) {
            return "https://vimeo.com/\(path[1])/\(hash)"
        }
        return "https://vimeo.com/\(path[1])"
    }

    /// Two front ends for the same video: the older `/embed/video/<id>` and the
    /// current `geo.dailymotion.com/player.html?video=<id>`, which is a shell
    /// that draws nothing at all without the script that configures it.
    private static func dailymotion(path: [String], query: [String: String]) -> String? {
        if let id = query["video"], isSafeToken(id) {
            return "https://www.dailymotion.com/video/\(id)"
        }
        guard path.count >= 3, path[0] == "embed", path[1] == "video", isSafeToken(path[2])
        else { return nil }
        return "https://www.dailymotion.com/video/\(path[2])"
    }

    /// The Twitch player names what it is playing in the query and refuses to
    /// run unless `parent` matches the page embedding it — so its `src` is the
    /// one embed on the table that is *guaranteed* to fail when opened on its
    /// own, whoever the reader is.
    private static func twitch(query: [String: String]) -> String? {
        if let clip = query["clip"], isSafeToken(clip) {
            return "https://clips.twitch.tv/\(clip)"
        }
        if let video = query["video"], isSafeToken(video) {
            // Ids are written bare and with the `v` the old URLs carried.
            let id = video.hasPrefix("v") ? String(video.dropFirst()) : video
            guard !id.isEmpty, id.allSatisfy(\.isASCII), id.allSatisfy(\.isNumber) else { return nil }
            return "https://www.twitch.tv/videos/\(id)"
        }
        if let channel = query["channel"], isSafeToken(channel) {
            return "https://www.twitch.tv/\(channel)"
        }
        return nil
    }

    /// `/e/<id>` is the embed, `/o/` and `/s/` its other spellings; the page is
    /// the id on its own.
    private static func streamable(path: [String]) -> String? {
        guard path.count >= 2, ["e", "o", "s"].contains(path[0]), isSafeToken(path[1])
        else { return nil }
        return "https://streamable.com/\(path[1])"
    }

    private static func loom(path: [String]) -> String? {
        guard path.count >= 2, path[0] == "embed", isSafeToken(path[1]) else { return nil }
        return "https://www.loom.com/share/\(path[1])"
    }

    /// `embed.ted.com/talks/<slug>`, and `/talks/lang/<code>/<slug>` for a talk
    /// embedded in a particular language. Both lead to the same public talk.
    private static func ted(path: [String]) -> String? {
        guard path.count >= 2, path[0] == "talks" else { return nil }
        let slug = path[1] == "lang" ? path.dropFirst(3).first : path[1]
        guard let slug, isSafeToken(slug) else { return nil }
        return "https://www.ted.com/talks/\(slug)"
    }

    /// `/embed/<kind>/<id>`, and `/embed-podcast/<kind>/<id>` from the older
    /// podcast widget. The kind is checked against the shapes Spotify actually
    /// has pages for rather than passed through, so a `src` naming something
    /// else cannot invent a URL.
    private static func spotify(path: [String]) -> String? {
        let kinds: Set<String> = ["track", "album", "artist", "playlist", "episode", "show"]
        guard path.count >= 3, path[0] == "embed" || path[0] == "embed-podcast",
              kinds.contains(path[1]), isSafeToken(path[2])
        else { return nil }
        return "https://open.spotify.com/\(path[1])/\(path[2])"
    }

    /// The widget is handed what to play as a `url` parameter. When that is the
    /// public permalink it is exactly what the card wants; when it is the other
    /// spelling widgets are generated with — `api.soundcloud.com/tracks/<id>` —
    /// there is no page behind it, and turning one into the other would take an
    /// API key and a request made on the reader's behalf.
    private static func soundCloud(query: [String: String]) -> String? {
        guard let target = query["url"],
              let components = URLComponents(string: target),
              // origin-rule: picks which card to draw. Its link goes out as an ordinary link.
              let host = components.host?.lowercased(),
              // origin-rule: as above.
              host == "soundcloud.com" || host == "www.soundcloud.com" || host == "m.soundcloud.com"
        else { return nil }
        let segments = components.path.split(separator: "/").map(String.init)
        guard !segments.isEmpty, segments.allSatisfy(isSafeToken) else { return nil }
        return "https://soundcloud.com/" + segments.joined(separator: "/")
    }

    /// The widget names the show as a `feed` path rather than a whole URL, so
    /// there is no host to check here — only segments to vouch for before they
    /// are put back behind Mixcloud's own. The trailing slash is part of how
    /// Mixcloud spells a permalink.
    private static func mixcloud(query: [String: String]) -> String? {
        guard let feed = query["feed"] else { return nil }
        let segments = feed.split(separator: "/").map(String.init)
        guard !segments.isEmpty, segments.allSatisfy(isSafeToken) else { return nil }
        return "https://www.mixcloud.com/" + segments.joined(separator: "/") + "/"
    }

    /// `/<show>/embed/episodes/<slug>` for an episode and `/<show>/embed` for
    /// the whole show: the public page is the same path with `embed` taken out.
    private static func anchor(path: [String]) -> String? {
        guard let embedIndex = path.firstIndex(of: "embed") else { return nil }
        var segments = path
        segments.remove(at: embedIndex)
        guard !segments.isEmpty, segments.allSatisfy(isSafeToken) else { return nil }
        return "https://anchor.fm/" + segments.joined(separator: "/")
    }

    /// `/posts/<id>/embed/v4`, whose page is the post the id already names.
    private static func audioboom(path: [String]) -> String? {
        guard path.count >= 2, path[0] == "posts", isSafeToken(path[1]) else { return nil }
        return "https://audioboom.com/posts/\(path[1])"
    }

    /// The first value for each name, since a repeated parameter is a malformed
    /// embed rather than a meaningful one and taking the first is what a player
    /// reading its own query would do.
    private static func queryValues(of components: URLComponents) -> [String: String] {
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard let value = item.value, values[item.name] == nil else { continue }
            values[item.name] = value
        }
        return values
    }

    /// Whether a fragment read out of an embed URL can be spliced into a
    /// canonical one as it stands.
    ///
    /// This is the whole safety story for `canonicalURL(for:)`, so it is an
    /// allow-list of the unreserved URL characters and nothing else: no `%`,
    /// which would let an encoded separator through; no `/`, `:`, `?`, `#`, `@`
    /// or `\`, which are the characters that could move the destination; and no
    /// quote or angle bracket, which is why nothing here can reach the
    /// attribute as markup. A provider id that needs more than this is a `src`
    /// the app declines to translate, not one it guesses at.
    private static func isSafeToken(_ token: String) -> Bool {
        !token.isEmpty && token.count <= 128 && token.allSatisfy { character in
            character.isASCII
                && (character.isLetter || character.isNumber || "-._~".contains(character))
        }
    }

    /// The host of a URL, or nil when there isn't one to name.
    ///
    /// A `src` with no host is nobody's embed: a relative frame resolves against
    /// the article's own base, and `mailto:` and friends have nothing to parse.
    /// A single-label host — `localhost`, or a bare `com` — is refused too,
    /// since it can't be a third-party embed worth linking to.
    private static func host(of url: String) -> String? {
        // A protocol-relative `//player.vimeo.com/video/1` parses here with a
        // host and no scheme, which is right — feeds write embeds that way, and
        // the renderer resolves the scheme from the document's own base.
        // origin-rule: picks which card to draw. Nothing is fetched from it.
        guard let host = URLComponents(string: url)?.host?.lowercased(),
              host.split(separator: ".").count >= 2
        else { return nil }
        return host
    }

    /// The last two labels, which is what the table is keyed by.
    private static func registrableDomain(of host: String) -> String {
        host.split(separator: ".").suffix(2).joined(separator: ".")
    }

    /// The host as the card prints it. `www.` carries no information and costs
    /// four characters of a line that has to fit on a phone.
    private static func displayHost(_ host: String) -> String {
        // origin-rule: only shown.
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The two characters that could end the attribute or start a tag, matching
    /// `HTMLSanitizer`'s own rule. `&` is left alone for the reason it is left
    /// alone there: the value arrives already entity-encoded, and escaping it
    /// twice turns `&amp;` in a query string into a literal `&amp;`.
    private static func escapedAttribute(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    /// A URL this file built, which is the one case where `&` *must* be
    /// escaped. `escapedAttribute` leaves it alone because it re-emits the
    /// body's own source text, where an ampersand already arrives encoded; a
    /// canonical URL is assembled here from literals, so `watch?v=x&t=30` is a
    /// bare `&` that has to become `&amp;` to survive the attribute. The rest
    /// cannot occur after `isSafeToken` and are escaped anyway, so this stays
    /// correct if the token rule is ever loosened.
    private static func escapedCanonical(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    /// Text content, which is a different job from an attribute value: this is
    /// the one string on the card that comes from the feed rather than from a
    /// literal, and `&` *is* escaped here because a hostname has no business
    /// carrying an entity in the first place.
    private static func escapedText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
