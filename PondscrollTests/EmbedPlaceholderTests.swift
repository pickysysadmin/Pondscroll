//
//  EmbedPlaceholderTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The card that stands in for every `<iframe>`.
///
/// Content JavaScript is off in every frame, so an embed could only ever draw
/// the provider's own "enable JavaScript" error card in the middle of the
/// article, with a dead link inside it — and loading it handed the reader's IP
/// address to that provider for the privilege. What the reader shows instead is
/// this, and it makes no request until it is tapped. (#67.)
@Suite("Embed placeholder")
struct EmbedPlaceholderTests {

    // MARK: - Recognition

    @Test("One entry covers every subdomain a provider fronts its player with")
    func providerMatchesOnRegistrableDomain() {
        let cases: [(String, String)] = [
            ("https://www.youtube.com/embed/abc123", "YouTube"),
            ("https://youtube.com/embed/abc123", "YouTube"),
            ("https://m.youtube.com/embed/abc123", "YouTube"),
            ("https://www.youtube-nocookie.com/embed/abc123", "YouTube"),
            ("https://youtu.be/abc123", "YouTube"),
            ("https://player.vimeo.com/video/76979871", "Vimeo"),
            ("https://vimeo.com/76979871", "Vimeo"),
            ("https://open.spotify.com/embed/track/xyz", "Spotify"),
            ("https://w.soundcloud.com/player/?url=x", "SoundCloud"),
            ("https://geo.dailymotion.com/player.html?video=x", "Dailymotion"),
            ("https://player.twitch.tv/?video=1", "Twitch"),
            ("https://bandcamp.com/EmbeddedPlayer/album=1", "Bandcamp")
        ]
        for (url, expected) in cases {
            #expect(EmbedPlaceholder.provider(for: url)?.name == expected, "\(url)")
        }
    }

    @Test("The host has to be the provider's, not merely contain its name")
    func providerRefusesLookalikeHosts() {
        // Two labels is only safe because the table is an allow-list: a
        // lookalike has to *equal* an entry, and none of these reduces to one.
        for url in [
            "https://youtube.com.attacker.example/embed/abc",
            "https://evil-youtube.com/embed/abc",
            "https://notvimeo.com/video/1",
            "https://spotify.com.evil.example/embed/x",
            "https://youtube.example/embed/abc"
        ] {
            #expect(EmbedPlaceholder.provider(for: url) == nil, "\(url)")
        }
    }

    @Test("A URL with no host belongs to nobody")
    func providerRefusesHostlessURLs() {
        for url in ["/embed/abc", "embed/abc", "mailto:a@example.com", "", "com"] {
            #expect(EmbedPlaceholder.provider(for: url) == nil, "\(url)")
        }
    }

    @Test("A protocol-relative embed is recognised, since feeds write them")
    func providerMatchesProtocolRelativeURLs() {
        // No scheme and a host: the renderer resolves the scheme from the
        // document's base, and the card should not be the thing that refuses.
        #expect(EmbedPlaceholder.provider(for: "//player.vimeo.com/video/1")?.name == "Vimeo")
    }

    // MARK: - The card

    @Test("The card names the provider and the thing it will do")
    func markupNamesProviderAndVerb() {
        let video = EmbedPlaceholder.markup(
            href: "https://www.youtube.com/embed/abc123",
            resolved: "https://www.youtube.com/embed/abc123"
        )
        #expect(video?.contains("Watch on YouTube") == true)
        #expect(video?.contains("href=\"https://www.youtube.com/embed/abc123\"") == true)
        #expect(video?.contains("class=\"reader-embed\"") == true)

        let audio = EmbedPlaceholder.markup(
            href: "https://open.spotify.com/embed/track/xyz",
            resolved: "https://open.spotify.com/embed/track/xyz"
        )
        #expect(audio?.contains("Listen on Spotify") == true, "a podcast is not watched")
    }

    @Test("Only the words are read aloud; the glyphs are decoration")
    func markupHidesGlyphsFromVoiceOver() {
        let card = EmbedPlaceholder.markup(
            href: "https://vimeo.com/1",
            resolved: "https://vimeo.com/1"
        )
        // The triangle and the arrow both carry `aria-hidden`, so VoiceOver
        // reads "Watch on Vimeo" and nothing else. That it is a link is
        // something VoiceOver announces on its own.
        #expect(card?.contains("aria-hidden=\"true\">\u{25B6}\u{FE0E}<") == true)
        #expect(card?.contains("aria-hidden=\"true\">\u{2197}<") == true)
    }

    @Test("The provider is recognised from what the renderer will navigate to")
    func markupRecognisesTheDecodedURL() {
        // `&#46;` is a `.` by the time WebKit reads the attribute, so this href
        // goes to attacker.example. Matching the raw text would have put
        // YouTube's name on a card that leads somewhere else — and now that
        // every frame is carded, it would also have *printed* a hostname the
        // tap doesn't go to, which is the more direct lie of the two.
        let card = EmbedPlaceholder.markup(
            href: "https://youtube.com&#46;attacker.example/embed/abc",
            resolved: "https://youtube.com.attacker.example/embed/abc"
        )
        #expect(card?.contains("YouTube") == false)
        #expect(card?.contains("Open embed on youtube.com.attacker.example") == true)
        #expect(
            card?.contains("href=\"https://youtube.com&#46;attacker.example/embed/abc\"") == true,
            "the link is still the source text, so the entity reaches WebKit intact"
        )
    }

    @Test("An unrecognised host is carded by name, not left to load")
    func markupNamesUnknownHosts() {
        // The case the known-host table used to let through as a live frame,
        // which is where the IP went. There is nothing honest to promise about
        // an embed the app has never seen beyond where tapping it goes, so the
        // card says that and carries no glyph.
        let card = EmbedPlaceholder.markup(
            href: "https://www.player.example/embed/1",
            resolved: "https://www.player.example/embed/1"
        )
        #expect(card?.contains("Open embed on player.example") == true, "`www.` earns no space")
        #expect(card?.contains("reader-embed-glyph") == false)
        #expect(card?.contains("href=\"https://www.player.example/embed/1\"") == true)
    }

    @Test("A URL that will not parse gets no card rather than a guessed one")
    func markupIsNilForUnparseableURLs() {
        // The hostname is the one string on the card that comes from the feed
        // rather than from a literal, so it matters where it can come from.
        // `URLComponents` refuses these outright, which is the first of two
        // defences — `escapedText` is the second, and exists so that the card
        // does not depend on this one staying as strict as it is today.
        for url in [
            "https://<script>x</script>.example/e",
            "https://a b.example/e",
            "http://[not-an-address]/e"
        ] {
            #expect(EmbedPlaceholder.markup(href: url, resolved: url) == nil, "\(url)")
        }
    }

    @Test("Only a URL with no host to name gets no card")
    func markupIsNilOnlyWithoutAHost() {
        for url in ["/embed/abc", "mailto:a@example.com", "", "com", "https://localhost/e"] {
            #expect(
                EmbedPlaceholder.markup(href: url, resolved: url) == nil,
                "\(url) has nothing for the reader to open"
            )
        }
    }

    @Test("A quote in the URL cannot break out of the attribute")
    func markupEscapesTheHref() {
        let card = EmbedPlaceholder.markup(
            href: "https://youtube.com/embed/a\"><script>x</script>",
            resolved: "https://youtube.com/embed/a"
        )
        #expect(card?.contains("<script>") == false)
        #expect(card?.contains("&quot;&gt;&lt;script") == false, "only `\"` and `<` are escaped")
        #expect(card?.contains("&quot;") == true)
        #expect(card?.contains("&lt;script") == true)
    }

    @Test("An ampersand in a query string survives the card")
    func markupLeavesEncodedAmpersandsAlone() {
        // Escaping `&` again would turn `&amp;` into a literal `&amp;` in the
        // URL the browser opens, which is the same rule `HTMLSanitizer` follows.
        let card = EmbedPlaceholder.markup(
            href: "https://www.youtube.com/embed/abc?start=30&amp;end=60",
            resolved: "https://www.youtube.com/embed/abc?start=30&end=60"
        )
        #expect(card?.contains("start=30&amp;end=60") == true)
    }
}
