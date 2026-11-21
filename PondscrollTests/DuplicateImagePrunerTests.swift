//
//  DuplicateImagePrunerTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The pass that takes back the images FreshRSS added.
///
/// Issue #70, reported from the reader: the lead image of a Fix The News post
/// shows at the top *and* the bottom, an Ars Technica story shows its picture
/// twice at the bottom, and BleepingComputer is fine. All three markup shapes
/// here were taken from the real feeds and from what the dev instance actually
/// serves for them, because the whole difficulty of this issue was that the
/// duplicate is invisible in the publisher's XML — it appears in the server's
/// rendering of it.
@Suite("Duplicate image pruning")
struct DuplicateImagePrunerTests {

    // MARK: - Fixtures

    /// The photo, and the square crop FreshRSS derives from the
    /// `<media:thumbnail>` nested inside Ars's `<media:content>`.
    private static let arsPhoto =
        "https://cdn.arstechnica.net/wp-content/uploads/2026/09/Spectrum_pillars-1152x648.jpg"
    private static let arsCrop =
        "https://cdn.arstechnica.net/wp-content/uploads/2026/09/Spectrum_pillars-500x500.jpg"

    /// One Substack image behind two CDN transforms. The `w_2400,c_limit`
    /// segment is the only difference, and the percent-encoded origin URL after
    /// it is identical.
    private static let substackInBody =
        "https://substackcdn.com/image/fetch/$s_!A78r!,w_2400,c_limit,f_auto,q_auto:good,"
        + "fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic"
        + "%2Fimages%2F07e741e4-c2f8-43bf-bb36-96041587ae2b_1920x1080.jpeg"
    private static let substackInEnclosure =
        "https://substackcdn.com/image/fetch/$s_!A78r!,f_auto,q_auto:good,"
        + "fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic"
        + "%2Fimages%2F07e741e4-c2f8-43bf-bb36-96041587ae2b_1920x1080.jpeg"

    /// Exactly what `rss.pickysysadmin.ca` appends to an Ars item, tag for tag.
    private static let arsEnclosure = """
        <figure class="enclosure">\
        <p><img class="enclosure-thumbnail" src="\(Self.arsCrop)" alt="" title="" /></p>\
        <p class="enclosure-content"><img src="\(Self.arsPhoto)" alt="" title="" /></p>\
        <p class="enclosure-credits">© Isar Aerospace</p>\
        </figure>
        """

    /// The `src` of every `<img>` left in `html`, in order — what the reader
    /// will actually draw.
    private func sources(in html: String) -> [String] {
        var found: [String] = []
        var rest = Substring(html)
        while let tag = rest.range(of: "<img") {
            guard let close = rest[tag.upperBound...].firstIndex(of: ">") else { break }
            let attributes = rest[tag.upperBound..<close]
            if let src = attributes.range(of: "src=\""),
               let quote = attributes[src.upperBound...].firstIndex(of: "\"") {
                found.append(String(attributes[src.upperBound..<quote]))
            }
            rest = rest[rest.index(after: close)...]
        }
        return found
    }

    // MARK: - The two reported shapes

    /// Ars: the article body carries no images at all, and both copies live in
    /// the enclosure. The crop comes *first*, which is why the rule reads the
    /// class rather than keeping whichever image it met first.
    @Test("Ars's square crop goes and its photo stays")
    func thumbnailLosesToTheImageItWasCroppedFrom() {
        let body = "<p>Isar Aerospace launched.</p>" + Self.arsEnclosure
        let pruned = DuplicateImagePruner.pruned(body)

        #expect(sources(in: pruned) == [Self.arsPhoto])
        #expect(pruned.contains("Isar Aerospace launched"))
    }

    /// The figure is doing real work here — it still frames the photo — so it
    /// stays, and so does the credit line under it.
    @Test("The enclosure figure and its credit survive when an image remains")
    func figureStaysWhenItStillHasAPicture() {
        let pruned = DuplicateImagePruner.pruned("<p>Story.</p>" + Self.arsEnclosure)

        #expect(pruned.contains("<figure class=\"enclosure\">"))
        #expect(pruned.contains("© Isar Aerospace"), "a credit belongs to the picture still shown")
    }

    /// Fix The News: the body opens with the image and the enclosure repeats it,
    /// so the copy at the bottom goes and the article keeps the one it wrote.
    @Test("A body image is not repeated by the enclosure below it")
    func enclosureRepeatOfABodyImageIsDropped() {
        let body = """
            <p><img src="\(Self.substackInBody)" /></p>\
            <p>352: The Knowledge. Dark oxygen.</p>\
            <figure class="enclosure">\
            <p class="enclosure-content"><img src="\(Self.substackInEnclosure)" /></p>\
            </figure>
            """
        let pruned = DuplicateImagePruner.pruned(body)

        #expect(sources(in: pruned) == [Self.substackInBody])
        #expect(!pruned.contains("<figure"), "an enclosure with nothing left in it is an empty frame")
        #expect(pruned.contains("Dark oxygen"))
    }

    /// The commonest shape of all, and the one the identity rule must not miss:
    /// the enclosure URL and the body URL are the same string.
    @Test("The same URL top and bottom leaves one image")
    func identicalURLIsDropped() {
        let url = "https://example.com/lead.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p><img src="\(url)"></p><p>Words.</p>\
            <figure class="enclosure"><p><img src="\(url)"></p></figure>
            """)

        #expect(sources(in: pruned) == [url])
    }

    // MARK: - What must not be taken

    /// BleepingComputer's shape: no enclosure, nothing to do. Asserted as
    /// identity rather than "no images lost", because this is the body most
    /// articles have and it should come back the same object it went in as.
    @Test("A body with no enclosure comes back untouched")
    func bodyWithoutEnclosureIsUnchanged() {
        let body = "<p>Hackers exploited a flaw.</p><p><img src=\"https://example.com/a.png\"></p>"
        #expect(DuplicateImagePruner.pruned(body) == body)
    }

    /// A publisher repeating an image is making a layout decision — a divider,
    /// a recurring logo — and no rule here has a claim on it.
    @Test("An image the article itself repeats is left alone")
    func repeatsInsideTheBodyAreKept() {
        let rule = "https://example.com/divider.png"
        let body = """
            <p><img src="\(rule)"></p><p>One.</p><p><img src="\(rule)"></p><p>Two.</p>\
            <figure class="enclosure"><p><img src="https://example.com/lead.jpg"></p></figure>
            """
        let pruned = DuplicateImagePruner.pruned(body)

        #expect(sources(in: pruned) == [rule, rule, "https://example.com/lead.jpg"])
    }

    /// A feed that sends `<media:thumbnail>` and nothing else has one image, and
    /// the thumbnail rule must not read it as the spare copy of a photo that
    /// was never there.
    @Test("A thumbnail with nothing to be a thumbnail of is kept")
    func loneThumbnailIsKept() {
        let pruned = DuplicateImagePruner.pruned("""
            <p>Story.</p><figure class="enclosure">\
            <p><img class="enclosure-thumbnail" src="\(Self.arsCrop)"></p></figure>
            """)

        #expect(sources(in: pruned) == [Self.arsCrop])
    }

    /// Fix The News also publishes audio episodes, whose enclosure is an mp3 and
    /// holds no image at all. "The figure has no images left" must not reach it.
    @Test("A podcast enclosure is not an empty figure")
    func audioEnclosureIsUntouched() {
        let body = """
            <p>Episode notes.</p>\
            <figure class="enclosure"><p class="enclosure-content">\
            <audio controls src="https://api.substack.com/feed/podcast/213780543/x.mp3"></audio>\
            </p></figure>
            """
        #expect(DuplicateImagePruner.pruned(body) == body)
    }

    /// And when such a block *does* also carry a duplicate image, the image goes
    /// and the player stays — the figure is the only thing holding it.
    @Test("A duplicate image leaves, but never takes a player with it")
    func figureWithMediaSurvivesLosingItsImage() {
        let url = "https://example.com/cover.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p><img src="\(url)"></p>\
            <figure class="enclosure"><p><img src="\(url)"></p>\
            <p><audio controls src="https://example.com/ep.mp3"></audio></p></figure>
            """)

        #expect(sources(in: pruned) == [url])
        #expect(pruned.contains("<audio"))
        #expect(pruned.contains("<figure"))
    }

    /// A link to the enclosed file is the same argument as the player.
    @Test("A figure keeps its download link after losing a duplicate image")
    func figureWithLinkSurvives() {
        let url = "https://example.com/cover.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p><img src="\(url)"></p>\
            <figure class="enclosure"><p><img src="\(url)"></p>\
            <p><a href="https://example.com/report.pdf">Report</a></p></figure>
            """)

        #expect(sources(in: pruned) == [url], "only the enclosure's copy goes")
        #expect(pruned.contains("report.pdf"))
    }

    // MARK: - Identity

    /// The case the naive test fails: two CDN transforms of one photo.
    @Test("Two transforms of one origin image are the same picture")
    func embeddedOriginURLDecidesIdentity() {
        #expect(
            DuplicateImagePruner.key(forSource: Self.substackInBody)
                == DuplicateImagePruner.key(forSource: Self.substackInEnclosure)
        )
        #expect(
            DuplicateImagePruner.key(forSource: Self.substackInBody)
                == "https://substack-post-media.s3.amazonaws.com/public/images/"
                + "07e741e4-c2f8-43bf-bb36-96041587ae2b_1920x1080.jpeg"
        )
    }

    /// The proxy form where the origin is a query parameter rather than a path
    /// segment. Reading to the end of the string would swallow `&w=800` and make
    /// two sizes of one image look like two images.
    @Test("A proxied URL in a query parameter stops at the next parameter")
    func embeddedOriginInQueryStopsAtAmpersand() {
        let small = "https://img.example.com/?url=https%3A%2F%2Forigin.example%2Fp.jpg&w=400"
        let large = "https://img.example.com/?url=https%3A%2F%2Forigin.example%2Fp.jpg&w=1600"

        #expect(DuplicateImagePruner.key(forSource: small) == "https://origin.example/p.jpg")
        #expect(
            DuplicateImagePruner.key(forSource: small)
                == DuplicateImagePruner.key(forSource: large)
        )
    }

    /// Two different pictures behind one script must not collapse. This is the
    /// reason the key drops nothing but the fragment: stripping query strings
    /// would make these equal and cost the reader an image.
    @Test("URLs differing only in their query stay different pictures")
    func queryStringIsPartOfIdentity() {
        #expect(
            DuplicateImagePruner.key(forSource: "https://example.com/photo.php?id=1")
                != DuplicateImagePruner.key(forSource: "https://example.com/photo.php?id=2")
        )
    }

    @Test("A fragment never names a different image")
    func fragmentIsIgnored() {
        #expect(
            DuplicateImagePruner.key(forSource: "https://example.com/a.jpg#one")
                == DuplicateImagePruner.key(forSource: "https://example.com/a.jpg")
        )
    }

    @Test("An entity-encoded separator is the separator it stands for")
    func ampersandEntityIsDecoded() {
        #expect(
            DuplicateImagePruner.key(forSource: "https://example.com/i?a=1&amp;b=2")
                == DuplicateImagePruner.key(forSource: "https://example.com/i?a=1&b=2")
        )
    }

    @Test("An image with no source is never anything else's duplicate")
    func emptySourceMatchesNothing() {
        let pruned = DuplicateImagePruner.pruned("""
            <p><img alt="one"></p>\
            <figure class="enclosure"><p><img alt="two"></p></figure>
            """)

        #expect(pruned.contains("alt=\"one\""))
        #expect(pruned.contains("alt=\"two\""))
    }

    // MARK: - Markup the walk has to survive

    /// Older FreshRSS wrapped enclosures in a `div`, and a store synced against
    /// one is still a store this reads.
    @Test("The older div-wrapped enclosure is recognised too")
    func divEnclosureIsRecognised() {
        let url = "https://example.com/lead.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p><img src="\(url)"></p>\
            <div class="enclosure"><p><img src="\(url)"></p></div>
            """)

        #expect(sources(in: pruned) == [url])
        #expect(!pruned.contains("class=\"enclosure\""))
    }

    /// `enclosure-thumbnail` contains the word `enclosure`, so a substring test
    /// would open a figure on the `img` itself and never close it.
    @Test("A class is matched as a token, not as a substring")
    func classIsMatchedByToken() {
        let body = "<p><img class=\"enclosure-thumbnail\" src=\"https://example.com/a.jpg\"></p>"
        #expect(DuplicateImagePruner.pruned(body) == body)
    }

    /// The cap in `ItemDTO.cappedContentHTML` cuts at a character count and can
    /// land inside an enclosure. Its images are still duplicates and still go;
    /// what must not happen is a wrapper removed over an extent that is a guess.
    @Test("An enclosure cut off mid-element loses its image and not its wrapper")
    func unclosedEnclosureIsHandled() {
        let url = "https://example.com/lead.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p><img src="\(url)"></p>\
            <figure class="enclosure"><p><img src="\(url)"></p>
            """)

        #expect(sources(in: pruned) == [url])
        #expect(pruned.contains("<figure"))
    }

    /// Only the container's own tag name is counted, so an inner `figure` must
    /// not be closed by the enclosure's `</figure>` or vice versa.
    @Test("A figure nested in an enclosure does not close it early")
    func nestedFigureDoesNotCloseTheEnclosure() {
        let url = "https://example.com/lead.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p><img src="\(url)"></p>\
            <figure class="enclosure"><figure><p><img src="\(url)"></p></figure>\
            <p class="enclosure-credits">© Someone</p></figure><p>After.</p>
            """)

        #expect(sources(in: pruned) == [url])
        #expect(!pruned.contains("© Someone"), "the whole enclosure goes, inner figure included")
        #expect(pruned.contains("<p>After.</p>"))
    }

    /// A code sample is text, not markup — including one that quotes the very
    /// markup this filter looks for.
    @Test("Markup quoted inside a script is not read as markup")
    func scriptContentIsNotParsed() {
        let body = """
            <p>Example:</p>\
            <script>var s = '<figure class="enclosure"><img src="https://example.com/a.jpg">';</script>\
            <p><img src="https://example.com/a.jpg"></p>
            """
        #expect(DuplicateImagePruner.pruned(body) == body)
    }

    /// `data-src` is a lazy-loading placeholder the renderer never fetches.
    /// Reading a name up to the first `-` would file it as this image's `src`.
    @Test("data-src is not read as src")
    func dataSrcIsNotASource() {
        let real = "https://example.com/real.jpg"
        let lazy = "https://example.com/placeholder.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p><img src="\(real)"></p>\
            <figure class="enclosure"><p><img data-src="\(lazy)" src="\(real)"></p></figure>
            """)

        #expect(sources(in: pruned) == [real], "the enclosure copy is a duplicate of the body's")
    }

    @Test("A comment holding markup is skipped")
    func commentsAreSkipped() {
        let body = """
            <p>One.</p><!-- <figure class="enclosure"><img src="https://example.com/a.jpg"> -->\
            <p><img src="https://example.com/a.jpg"></p>
            """
        #expect(DuplicateImagePruner.pruned(body) == body)
    }

    /// Two enclosures for one image — a feed sending the same picture as both an
    /// `<enclosure>` and a `<media:content>`.
    @Test("A second enclosure carrying the first one's image is dropped")
    func secondEnclosureIsDropped() {
        let url = "https://example.com/lead.jpg"
        let pruned = DuplicateImagePruner.pruned("""
            <p>Story.</p>\
            <figure class="enclosure"><p><img src="\(url)"></p></figure>\
            <figure class="enclosure"><p><img src="\(url)"></p></figure>
            """)

        #expect(sources(in: pruned) == [url])
    }

    @Test("An empty body is not a special case")
    func emptyBody() {
        #expect(DuplicateImagePruner.pruned("") == "")
    }
}
