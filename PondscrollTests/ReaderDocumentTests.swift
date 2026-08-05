//
//  ReaderDocumentTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The reader's CSS, which is the one part of Pane 3 a unit test can reach —
/// a `WKWebView` renders the result and nothing here can assert on pixels.
@Suite("Reader document")
struct ReaderDocumentTests {

    private func html(
        body: String = "<p>Hello</p>",
        size: Double = 17,
        family: ReaderFontFamily = .system,
        isDark: Bool = false
    ) -> String {
        ReaderDocument.html(
            body: body,
            typography: ReaderTypography(fontSize: size, family: family),
            isDark: isDark
        )
    }

    /// Every `--reader-*` name the string sets.
    private func customProperties(in text: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: "--reader-[a-z-]+")
        let range = NSRange(text.startIndex..., in: text)
        let names = pattern.matches(in: text, range: range).compactMap { match -> String? in
            Range(match.range, in: text).map { String(text[$0]) }
        }
        return Set(names)
    }

    @Test("Feed HTML is injected as markup, not escaped into text")
    func bodyIsInjectedRaw() {
        // Escaping it would render every article as its own source.
        let document = html(body: "<figure><img src=\"a.png\"></figure>")
        #expect(document.contains("<figure><img src=\"a.png\"></figure>"))
    }

    @Test("Font size lands as whole pixels")
    func fontSizeIsWholePixels() {
        #expect(html(size: 21.4).contains("--reader-font-size: 21px;"))
    }

    @Test("Each family writes its own stack")
    func familyWritesItsStack() {
        for family in ReaderFontFamily.allCases {
            #expect(html(family: family).contains("--reader-font-family: \(family.cssStack);"))
        }
    }

    @Test("Light and dark documents carry the matching palette")
    func themeColorsFollowTheAppearance() {
        #expect(html(isDark: false).contains(ReaderDocument.Theme.light.background))
        #expect(html(isDark: false).contains("color-scheme: light"))
        #expect(html(isDark: true).contains(ReaderDocument.Theme.dark.background))
        #expect(html(isDark: true).contains("color-scheme: dark"))
        #expect(ReaderDocument.Theme.light != ReaderDocument.Theme.dark)
    }

    @Test("The restyle script sets exactly what the document sets")
    func scriptAndDocumentAgree() {
        // If these drift, a font change silently stops applying to whichever
        // property the script forgot — and only in an already-loaded article,
        // which is the hardest case to notice.
        let document = html()
        let script = ReaderDocument.styleScript(typography: .default, isDark: false)

        #expect(customProperties(in: script) == customProperties(in: document))
    }

    @Test("The script restyles in place rather than reloading")
    func scriptTargetsTheRootElement() {
        let script = ReaderDocument.styleScript(
            typography: ReaderTypography(fontSize: 24, family: .serif),
            isDark: true
        )
        #expect(script.contains("document.documentElement.style.setProperty"))
        #expect(script.contains("'24px'"))
        #expect(script.contains(ReaderDocument.Theme.dark.foreground))
        #expect(!script.contains("location.reload"))
    }

    @Test("No font stack can break out of the script's string literal")
    func familyStacksAreQuoteFree() {
        // The stacks are interpolated into a JavaScript single-quoted string.
        // A quote or a backslash in one would end the literal early.
        for family in ReaderFontFamily.allCases {
            #expect(!family.cssStack.contains("'"))
            #expect(!family.cssStack.contains("\""))
            #expect(!family.cssStack.contains("\\"))
        }
    }

    @Test("Images and tables are constrained to the viewport")
    func mediaIsConstrained() {
        // A feed body full of 2000px images scrolls sideways otherwise, which
        // on iPhone is indistinguishable from a broken layout.
        let document = html()
        #expect(document.contains("max-width: 100%"))
        #expect(document.contains("width=device-width"))
    }
}
