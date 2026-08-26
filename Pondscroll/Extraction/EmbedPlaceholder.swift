//
//  EmbedPlaceholder.swift
//  Pondscroll
//

import Foundation

/// The card that stands in for a video or audio embed the reader cannot play.
///
/// **Why there is anything to stand in for.** Two controls in this app decide
/// that no script-driven embed will ever run: `ArticleWebView.makeConfiguration`
/// turns content JavaScript off for every frame in the document, and
/// `HTMLSanitizer.allowedSandboxTokens` withholds `allow-scripts` from every
/// `<iframe>` independently of it. Both are deliberate and neither is going
/// anywhere. What the reader used to do was load the embed anyway, so a YouTube
/// frame drew the provider's own black error card — "enable JavaScript if it is
/// disabled in your browser" — in the middle of the article, with a dead link
/// inside it, since the forced sandbox grants neither `allow-popups` nor
/// top-frame navigation. That is worse than either playing the video or leaving
/// it out: it reads as a broken app, and it strands the reader away from
/// content the article is actively pointing at. (#67, split out of #66.)
///
/// **A known-host table rather than every `iframe`.** An embed that is a script
/// wearing an `<iframe>` cannot be told apart from a static one by looking at
/// the markup, so replacing every frame would take the rare genuinely-static
/// embed with it. Recognising the hosts whose embeds are *known* to be players
/// means a frame this table has never heard of keeps exactly today's behaviour
/// — the change can only improve the outcome, never regress one. The cost of a
/// miss is the error card the reader already gets, and the fix for a miss is
/// one line here.
///
/// **No thumbnail, and no request made on the reader's behalf.** YouTube's
/// poster URL is derivable from the video id with no API call, which makes it
/// tempting; it is still a third-party fetch the reader did not ask for, sent
/// from the reader's address the moment an article is scrolled past, and it
/// would be the only such fetch in the document that isn't in the body's own
/// markup. The provider's name is enough to say what the card leads to.
///
/// **Where this sits.** `HTMLSanitizer` is the only thing in the app that parses
/// the body, so recognition has to be called from there — but the sanitizer is a
/// filter, and a table of media companies is not filtering. The markup lives
/// here, the CSS that draws it lives with all the other reader CSS in
/// `ReaderDocument`, and the sanitizer only asks whether this `src` has a card.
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

    /// The card's markup, or nil when this is not an embed the app recognises
    /// and the frame should be left to the sanitizer's ordinary path.
    ///
    /// **Two spellings of the same URL, and they do different jobs.** `href` is
    /// the `src` exactly as the body wrote it, which is what the card links to —
    /// re-emitting the source text is what keeps `&amp;` in a query string from
    /// being handed back as a bare `&`. `resolved` is that URL with entity
    /// references decoded, which is what WebKit will actually navigate to, and
    /// therefore the only spelling it is safe to *recognise* from: matching the
    /// raw text would let `https://youtube.com&#46;attacker.example/x` wear
    /// YouTube's name on a card that goes somewhere else.
    ///
    /// The link needs no target, no `rel` and no scheme check of its own. A tap
    /// on it arrives at `ArticleWebView.route` as `.linkActivated` on the main
    /// frame, which is the same path the header's own headline link takes out to
    /// the browser, and `policy` refuses anything that isn't `http`/`https`
    /// before the system opener sees it.
    static func markup(href: String, resolved: String) -> String? {
        guard let provider = provider(for: resolved) else { return nil }
        return """
            <a class="reader-embed" href="\(escapedAttribute(href))">\
            <span class="reader-embed-glyph" aria-hidden="true">\(provider.medium.glyph)</span>\
            <span class="reader-embed-label">\(provider.medium.verb) \(provider.name)</span>\
            <span class="reader-embed-arrow" aria-hidden="true">\u{2197}</span>\
            </a>
            """
    }

    /// The provider a URL belongs to, by the last two labels of its host.
    ///
    /// A `src` with no host is nobody's embed: a relative frame resolves against
    /// the article's own base, and `mailto:` and friends have nothing to parse.
    static func provider(for url: String) -> Provider? {
        // A protocol-relative `//player.vimeo.com/video/1` parses here with a
        // host and no scheme, which is right — feeds write embeds that way, and
        // the renderer resolves the scheme from the document's own base.
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return nil }
        let labels = host.split(separator: ".")
        guard labels.count >= 2 else { return nil }
        return providers[labels.suffix(2).joined(separator: ".")]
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
}
