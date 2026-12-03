//
//  ImageNotesTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Where an image's hover text lands, and when it's left out (#119).
@Suite("Image notes")
struct ImageNotesTests {

    private func note(_ text: String) -> String { ImageNotes.markup(for: text) }

    private func annotated(_ html: String, title: String = "Article") -> String {
        ImageNotes.annotated(html, articleTitle: title)
    }

    // MARK: - Placement

    @Test("xkcd's shape: the note follows the image")
    func bareImage() {
        let html = #"<img src="https://imgs.xkcd.com/comics/x.png" title="The joke." alt="Comic Title">"#
        #expect(annotated(html, title: "Comic Title") == html + note("The joke."))
    }

    @Test("A self-closed image is read the same")
    func selfClosedImage() {
        let html = #"<img src="a.png" title="The joke." />"#
        #expect(annotated(html) == html + note("The joke."))
    }

    @Test("Unquoted and single-quoted titles are both read")
    func attributeQuoting() {
        #expect(annotated("<img src=a.png title=Joke>") == "<img src=a.png title=Joke>" + note("Joke"))
        #expect(annotated("<img src='a.png' title='A joke'>") == "<img src='a.png' title='A joke'>" + note("A joke"))
    }

    @Test("A linked image's note goes after the link, so tapping it doesn't follow the link")
    func linkedImage() {
        let html = #"<a href="https://e.com"><img src="a.png" title="Joke"></a><p>Next</p>"#
        let expected = #"<a href="https://e.com"><img src="a.png" title="Joke"></a>"#
            + note("Joke") + "<p>Next</p>"
        #expect(annotated(html) == expected)
    }

    @Test("Inside a paragraph, the note goes after the paragraph rather than splitting it")
    func imageInParagraph() {
        let html = #"<p><a href="x"><img src="a.png" title="Joke"></a> words</p><p>Next</p>"#
        let expected = #"<p><a href="x"><img src="a.png" title="Joke"></a> words</p>"#
            + note("Joke") + "<p>Next</p>"
        #expect(annotated(html) == expected)
    }

    @Test("A paragraph the body never closed ends at the next block")
    func unclosedParagraph() {
        let html = #"<p><img src="a.png" title="Joke"><p>Next</p>"#
        let expected = #"<p><img src="a.png" title="Joke">"# + note("Joke") + "<p>Next</p>"
        #expect(annotated(html) == expected)
    }

    @Test("A picture element's note goes after the picture")
    func pictureElement() {
        let html = #"<picture><source srcset="a.webp"><img src="a.png" title="Joke"></picture>"#
        #expect(annotated(html) == html + note("Joke"))
    }

    @Test("In a figure, the note goes below the caption")
    func figureWithCaption() {
        let html = #"<figure><img src="a.png" title="Joke"><figcaption>A caption</figcaption></figure>"#
        let expected = #"<figure><img src="a.png" title="Joke"><figcaption>A caption</figcaption>"#
            + note("Joke") + "</figure>"
        #expect(annotated(html) == expected)
    }

    @Test("A figure with no caption still holds its note")
    func figureWithoutCaption() {
        let html = #"<figure><a href="x"><img src="a.png" title="Joke"></a></figure>"#
        let expected = #"<figure><a href="x"><img src="a.png" title="Joke"></a>"# + note("Joke") + "</figure>"
        #expect(annotated(html) == expected)
    }

    @Test("Each image gets its own note, in order")
    func severalImages() {
        let html = #"<img src="1.png" title="One"><p>Between</p><img src="2.png" title="Two">"#
        let expected = #"<img src="1.png" title="One">"# + note("One")
            + #"<p>Between</p><img src="2.png" title="Two">"# + note("Two")
        #expect(annotated(html) == expected)
    }

    @Test("A body cut off inside a wrapper keeps the note, at the end")
    func truncatedBody() {
        let html = #"<a href="x"><img src="a.png" title="Joke">"#
        #expect(annotated(html) == html + note("Joke"))
    }

    // MARK: - Left out

    @Test("A body with no titled image comes back unchanged")
    func untouched() {
        let html = #"<p>Text</p><img src="a.png" alt="A description"><figure><img src="b.png"></figure>"#
        #expect(annotated(html) == html)
    }

    @Test("An empty or blank title is no note")
    func emptyTitle() {
        let html = #"<img src="a.png" title=""><img src="b.png" title="   ">"#
        #expect(annotated(html) == html)
    }

    @Test("xkcd as FreshRSS delivers it: the joke in both title and alt is still a note")
    func titleRepeatsAlt() {
        let joke = "The universe is darker than your body is wet, and the universe contains more "
            + "dark matter than water, but the fraction of the universe that&#39;s water is much "
            + "larger than the fraction of your body that&#39;s dark matter."
        let html = #"<img loading="lazy" src="https://imgs.xkcd.com/comics/dark_water.png" "#
            + #"title="\#(joke)" alt="\#(joke)">"#
        #expect(annotated(html, title: "Dark Water") == html + note(joke))
    }

    @Test("A title that repeats the article's headline is left out")
    func titleRepeatsHeadline() {
        let html = #"<img src="a.png" title="Barrel &amp; Fish">"#
        #expect(annotated(html, title: "Barrel & Fish") == html)
    }

    @Test("A title that repeats the figure's caption is left out")
    func titleRepeatsCaption() {
        let html = #"<figure><img src="a.png" title="The stage, at night"><figcaption>The <em>stage</em>, at night</figcaption></figure>"#
        #expect(annotated(html) == html)
    }

    @Test("Only an image's title counts, not a link's or a paragraph's")
    func otherTitlesIgnored() {
        let html = #"<p title="para"><a href="x" title="link">text</a></p>"#
        #expect(annotated(html) == html)
    }

    @Test("Markup inside a script or comment isn't read as an image")
    func rawTextSkipped() {
        let html = #"<!-- <img src="a.png" title="Hidden"> --><p>Text</p>"#
        #expect(annotated(html) == html)
    }

    // MARK: - Escaping

    @Test("A title can't become markup")
    func titleIsText() {
        let markup = ImageNotes.markup(for: "<script>alert(1)</script>")
        #expect(!markup.contains("<script>"))
        #expect(markup.contains("&lt;script&gt;"))
    }

    @Test("Entities in the title are kept as the body spelled them")
    func entitiesKept() {
        let html = #"<img src="a.png" title="It&#8217;s &quot;fine&quot;">"#
        #expect(annotated(html).contains("<p>It&#8217;s &quot;fine&quot;</p>"))
    }

    @Test("The note is a collapsed disclosure with the reader's label and class")
    func markupShape() {
        let markup = ImageNotes.markup(for: "Joke")
        #expect(markup == #"<details class="reader-image-note"><summary>Hover text</summary><p>Joke</p></details>"#)
        // Collapsed: no `open` attribute.
        #expect(!markup.contains(" open"))
    }

    @Test("The reader's stylesheet styles the note")
    func stylesheetHasTheRule() {
        let document = ReaderDocument.html(
            header: ReaderDocument.Header(title: "T", dateLine: "", byline: "", url: nil),
            body: "",
            typography: .default,
            isDark: false
        )
        #expect(document.contains(".\(ImageNotes.noteClass) {"))
    }
}
