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
        #expect(
            video?.contains("href=\"https://www.youtube.com/watch?v=abc123\"") == true,
            "the card opens the page, not the player the frame would have loaded"
        )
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
        // An unrecognised host, because that is the path where the feed's own
        // text reaches the attribute. A card that could be translated is built
        // from literals instead, which `canonicalURLIgnoresTheRawHref` covers.
        let card = EmbedPlaceholder.markup(
            href: "https://player.example/embed/a\"><script>x</script>",
            resolved: "https://player.example/embed/a"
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
            href: "https://player.example/embed/abc?start=30&amp;end=60",
            resolved: "https://player.example/embed/abc?start=30&end=60"
        )
        #expect(card?.contains("start=30&amp;end=60") == true)
    }

    // MARK: - The page an embed stands for

    @Test("A player URL is translated into the page a browser can open")
    func canonicalURLTranslatesKnownPlayers() {
        // The left column is the shape feeds actually write; the right is what
        // the provider serves to somebody who followed a link. (#68.)
        let cases: [(String, String)] = [
            // The one from the report: FixTheNews writes every video this way,
            // and YouTube answers a top-level request for it with "Video player
            // configuration error — Error 153".
            ("https://www.youtube-nocookie.com/embed/xbBdIG--b58?rel=0&autoplay=0&enablejsapi=0",
             "https://www.youtube.com/watch?v=xbBdIG--b58"),
            ("https://www.youtube.com/embed/abc123", "https://www.youtube.com/watch?v=abc123"),
            ("https://www.youtube.com/v/abc123", "https://www.youtube.com/watch?v=abc123"),
            ("https://www.youtube.com/embed/videoseries?list=PL9tY",
             "https://www.youtube.com/playlist?list=PL9tY"),
            ("https://player.vimeo.com/video/76979871", "https://vimeo.com/76979871"),
            ("https://player.vimeo.com/video/76979871?h=8272103f6e",
             "https://vimeo.com/76979871/8272103f6e"),
            ("https://geo.dailymotion.com/player.html?video=x7tgad0",
             "https://www.dailymotion.com/video/x7tgad0"),
            ("https://www.dailymotion.com/embed/video/x7tgad0",
             "https://www.dailymotion.com/video/x7tgad0"),
            ("https://player.twitch.tv/?channel=esl_sc2&parent=example.com",
             "https://www.twitch.tv/esl_sc2"),
            ("https://player.twitch.tv/?video=v126482585", "https://www.twitch.tv/videos/126482585"),
            ("https://clips.twitch.tv/embed?clip=AwkwardHelplessSalamander",
             "https://clips.twitch.tv/AwkwardHelplessSalamander"),
            ("https://streamable.com/e/moo1x", "https://streamable.com/moo1x"),
            ("https://www.loom.com/embed/e5e4e8", "https://www.loom.com/share/e5e4e8"),
            ("https://embed.ted.com/talks/my_talk", "https://www.ted.com/talks/my_talk"),
            ("https://embed.ted.com/talks/lang/en/my_talk", "https://www.ted.com/talks/my_talk"),
            ("https://open.spotify.com/embed/track/xyz", "https://open.spotify.com/track/xyz"),
            ("https://open.spotify.com/embed-podcast/episode/xyz",
             "https://open.spotify.com/episode/xyz"),
            ("https://w.soundcloud.com/player/?url=https%3A%2F%2Fsoundcloud.com%2Fartist%2Ftrack&auto_play=false",
             "https://soundcloud.com/artist/track"),
            ("https://www.mixcloud.com/widget/iframe/?feed=%2Fshow%2Fepisode%2F",
             "https://www.mixcloud.com/show/episode/"),
            ("https://anchor.fm/my-show/embed/episodes/ep-one-abc123",
             "https://anchor.fm/my-show/episodes/ep-one-abc123"),
            ("https://embeds.audioboom.com/posts/8123456/embed/v4",
             "https://audioboom.com/posts/8123456")
        ]
        for (embed, page) in cases {
            #expect(EmbedPlaceholder.canonicalURL(for: embed) == page, "\(embed)")
        }
    }

    @Test("A timestamp survives, since the article pointed at a moment")
    func canonicalURLKeepsTheStartTime() {
        // `start` is the one embed parameter that changes what the reader sees.
        // `rel`, `showinfo` and the rest only configured a player that is not
        // being drawn, so they go.
        #expect(
            EmbedPlaceholder.canonicalURL(for: "https://www.youtube.com/embed/abc?start=90&rel=0")
                == "https://www.youtube.com/watch?v=abc&t=90"
        )
        #expect(
            EmbedPlaceholder.canonicalURL(for: "https://www.youtube.com/embed/abc?start=1m30s")
                == "https://www.youtube.com/watch?v=abc",
            "a start that is not a count of seconds is dropped, not guessed at"
        )
    }

    @Test("An ampersand this file wrote is escaped, unlike one the feed wrote")
    func markupEscapesAmpersandsItGenerates() {
        // The other half of the rule the test above states: `escapedAttribute`
        // leaves `&` alone because it re-emits source text that arrives already
        // encoded. A canonical URL is assembled from literals, so its `&` is
        // bare and has to be escaped to survive the attribute.
        let card = EmbedPlaceholder.markup(
            href: "https://www.youtube.com/embed/abc?start=90",
            resolved: "https://www.youtube.com/embed/abc?start=90"
        )
        #expect(card?.contains("href=\"https://www.youtube.com/watch?v=abc&amp;t=90\"") == true)
    }

    @Test("An embed with no page behind it keeps the URL it came with")
    func canonicalURLLeavesUntranslatableEmbedsAlone() {
        // White-label players whose embed page is the only page, and ids that
        // name the work in a spelling the public URL does not contain. Guessing
        // at these would take a request made on the reader's behalf, which is
        // the thing the card exists to avoid.
        for url in [
            "https://fast.wistia.net/embed/iframe/abc123",
            "https://players.brightcove.net/1234/default_default/index.html?videoId=567",
            "https://bandcamp.com/EmbeddedPlayer/album=123456/size=large",
            "https://rumble.com/embed/v1abc2/?pub=4",
            "https://odysee.com/$/embed/my-video/abc123",
            "https://player.simplecast.com/abc-123-def",
            "https://player.megaphone.fm/ABC1234567890",
            "https://html5-player.libsyn.com/embed/episode/id/12345678",
            "https://pca.st/episode/abc-123",
            "https://youtu.be/abc123",
            "https://www.player.example/embed/1"
        ] {
            #expect(EmbedPlaceholder.canonicalURL(for: url) == nil, "\(url)")
        }
    }

    @Test("A widget pointed at the API has no page to open")
    func canonicalURLRefusesSoundCloudAPIPermalinks() {
        // The other spelling SoundCloud widgets are generated with. Turning
        // `api.soundcloud.com/tracks/<id>` into a permalink takes an API key and
        // a request, so the card keeps the widget URL and says so honestly.
        #expect(
            EmbedPlaceholder.canonicalURL(
                for: "https://w.soundcloud.com/player/?url=https%3A%2F%2Fapi.soundcloud.com%2Ftracks%2F123"
            ) == nil
        )
    }

    @Test("Nothing from the feed can move where a translated card goes")
    func canonicalURLRefusesUnsafeFragments() {
        // Every canonical URL is a literal host with fragments spliced in, so
        // the fragments are the whole attack surface: anything carrying a
        // separator, a scheme, an authority or markup is refused outright and
        // the card falls back to the URL the body wrote.
        for url in [
            "https://www.youtube.com/embed/javascript:alert(1)",
            "https://player.vimeo.com/video/1%22%3E%3Cscript%3E",
            "https://player.twitch.tv/?channel=a%2F..%2Fb",
            "https://w.soundcloud.com/player/?url=https%3A%2F%2Fattacker.example%2Fx",
            "https://www.mixcloud.com/widget/iframe/?feed=https%3A%2F%2Fattacker.example%2Fx"
        ] {
            #expect(EmbedPlaceholder.canonicalURL(for: url) == nil, "\(url)")
        }
    }

    @Test("A translated card is built from literals, not from the feed's text")
    func canonicalURLIgnoresTheRawHref() {
        // The raw `href` is only re-emitted for a card that could not be
        // translated. Here it can be, so the quote-and-tag payload in the
        // source text never reaches the attribute at all.
        let card = EmbedPlaceholder.markup(
            href: "https://www.youtube.com/embed/abc\"><script>x</script>",
            resolved: "https://www.youtube.com/embed/abc"
        )
        #expect(card?.contains("href=\"https://www.youtube.com/watch?v=abc\"") == true)
        #expect(card?.contains("script") == false)
    }

    @Test("The card is translated from what the renderer would navigate to")
    func canonicalURLReadsTheDecodedURL() {
        // The same rule the provider name follows, for the same reason: read
        // the raw text and a card could print one host and open another.
        let card = EmbedPlaceholder.markup(
            href: "https://youtube.com&#46;attacker.example/embed/abc",
            resolved: "https://youtube.com.attacker.example/embed/abc"
        )
        #expect(card?.contains("youtube.com/watch") == false)
    }
}
