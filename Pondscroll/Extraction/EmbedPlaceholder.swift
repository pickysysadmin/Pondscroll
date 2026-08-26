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
        let link = "<a class=\"reader-embed\" href=\"\(escapedAttribute(href))\">"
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
