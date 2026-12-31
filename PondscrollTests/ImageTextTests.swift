//
//  ImageTextTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import CoreGraphics
import CoreText
import ImageIO
@testable import Pondscroll

/// Counting the words in a web comic's images (#118): which images are read,
/// what Vision makes of one, and how the count reaches the reader's estimate.
@Suite("Words in images")
struct ComicImagesTests {

    private let base = URL(string: "https://licherally.com/index.html?pg=7")

    @Test("A comic's one image is a candidate")
    func comicImageIsACandidate() {
        // Licherally's feed item, as it arrives.
        let html = """
            The knight is curious about how the lich gets things done
            <img src="https://licherally.com/img/comics/pg7.png">
            """
        #expect(ComicImages.candidates(in: html, textWords: 11, baseURL: base)
            == [URL(string: "https://licherally.com/img/comics/pg7.png")!])
    }

    @Test("Relative sources resolve against the article, as the web view resolves them")
    func relativeSourcesResolve() {
        let html = #"<img alt="x" src='img/comics/pg6.png'><img src=/img/a.png>"#
        #expect(ComicImages.candidates(in: html, textWords: 0, baseURL: base) == [
            URL(string: "https://licherally.com/img/comics/pg6.png")!,
            URL(string: "https://licherally.com/img/a.png")!,
        ])
    }

    @Test("Entities in a source are decoded, and a repeated image is read once")
    func sourcesAreDecodedAndDeduplicated() {
        let html = """
            <img src="https://example.com/c.png?a=1&amp;b=2">
            <img src="https://example.com/c.png?a=1&b=2">
            """
        #expect(ComicImages.candidates(in: html, textWords: 0, baseURL: nil)
            == [URL(string: "https://example.com/c.png?a=1&b=2")!])
    }

    @Test("Only https images are read, and data-src is not a source")
    func onlyHTTPSSources() {
        let html = """
            <img src="http://example.com/plain.png">
            <img src="data:image/png;base64,AAAA">
            <img data-src="https://example.com/lazy.png">
            """
        #expect(ComicImages.candidates(in: html, textWords: 0, baseURL: nil).isEmpty)
    }

    @Test("An article with plenty of words of its own is left alone")
    func wordyArticlesAreSkipped() {
        let html = #"<img src="https://example.com/photo.jpg">"#
        #expect(ComicImages.candidates(
            in: html, textWords: ComicImages.maximumTextWords + 1, baseURL: nil
        ).isEmpty)
    }

    @Test("A gallery is left alone")
    func galleriesAreSkipped() {
        let html = (0...ComicImages.maximumImages)
            .map { #"<img src="https://example.com/\#($0).jpg">"# }
            .joined()
        #expect(ComicImages.candidates(in: html, textWords: 0, baseURL: nil).isEmpty)
    }
}

@Suite("Recognising text in an image", .serialized)
struct ImageTextRecognitionTests {

    @Test("Vision reads the words drawn into an image")
    func readsDrawnText() async throws {
        let data = try ImageFixture.png(lines: ["THE LICH INSPECTS THE LATEST PIT", "WATCH YOUR STEP"])
        #expect(try await ImageTextCounter.words(inImageData: data) == 9)
    }

    @Test("An image too small to be a comic counts nothing")
    func tinyImagesAreSkipped() async throws {
        let data = try ImageFixture.png(lines: ["HI"], width: 100, lineHeight: 40)
        #expect(try await ImageTextCounter.words(inImageData: data) == 0)
    }

    /// The extractor's page fetch has its own tests. This is the image fetch,
    /// which has its own limit (#137). The picture is whole, so only the limit
    /// can turn its words into none.
    // THREAT-MODEL I16
    @Test("An image past the limit is refused, and one under it is read")
    func oversizedImagesAreRefused() async throws {
        defer { StubURLProtocol.reset() }
        let picture = try ImageFixture.png(lines: ["THE LICH INSPECTS THE LATEST PIT", "WATCH YOUR STEP"])
        let padding = Data(count: ImageTextCounter.maximumBytes)
        StubURLProtocol.install { request in
            .ok(request.path == "/big.png" ? picture + padding : picture)
        }
        let counter = ImageTextCounter(session: StubURLProtocol.makeSession())
        // Numeric, so nothing is looked up.
        let host = URL(string: "https://93.184.216.34")!

        #expect(await counter.wordCount(in: [host.appending(path: "ok.png")]) == 9)
        #expect(await counter.wordCount(in: [host.appending(path: "big.png")]) == 0)
    }

    // THREAT-MODEL I14, I15
    @Test("An image at a private address is never requested, redirected there or not")
    func privateImagesAreRefused() async throws {
        defer { StubURLProtocol.reset() }
        StubURLProtocol.install { _ in .redirect(to: URL(string: "https://10.0.0.5/b.png")!) }
        let counter = ImageTextCounter(session: StubURLProtocol.makeSession())

        _ = await counter.wordCount(in: [URL(string: "https://10.0.0.5/a.png")!])
        #expect(StubURLProtocol.requests.isEmpty)

        _ = await counter.wordCount(in: [URL(string: "https://93.184.216.34/a.png")!])
        #expect(StubURLProtocol.requests.map { $0.url.host() } == ["93.184.216.34"])
    }

    @Test("Bytes that aren't an image count nothing")
    func garbageCountsNothing() async throws {
        #expect(try await ImageTextCounter.words(inImageData: Data("<html>".utf8)) == 0)
    }
}

@Suite("Words in images reach the reader's estimate")
@MainActor
struct ImageTextReaderTests {

    private final class StubCounter: ImageTextCounting, @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [[URL]] = []
        let words: Int

        init(words: Int) { self.words = words }

        var calls: [[URL]] { lock.withLock { requests } }

        func wordCount(in images: [URL]) async -> Int {
            lock.withLock { requests.append(images) }
            return words
        }
    }

    private func model(
        counter: StubCounter,
        enabled: @escaping @MainActor () -> Bool = { true }
    ) throws -> (SwiftDataStore, ArticleReaderModel) {
        let store = try makeTestStore()
        let queue = PendingOperationQueue(articles: store, operations: store)
        let model = ArticleReaderModel(
            articles: store,
            queue: queue,
            extractor: FakeFullTextExtractor(),
            imageText: counter,
            countsImageText: enabled
        )
        return (store, model)
    }

    private func seed(_ store: SwiftDataStore, body: String) async throws -> String {
        let id = Sample.itemID(1)
        try await store.upsert([
            Sample.item(id: id, url: "https://licherally.com/index.html?pg=6", body: body)
        ])
        return id
    }

    private let comic = """
        The lich inspects the latest pit
        <img src="https://licherally.com/img/comics/pg6.png">
        """

    /// The count lands on a task of its own, after `open(_:)` returns.
    private func waitForImageWords(_ model: ArticleReaderModel) async {
        for _ in 0..<200 where model.imageWordCount == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("A comic's image words are added to its estimate")
    func comicWordsAreAdded() async throws {
        let counter = StubCounter(words: 40)
        let (store, model) = try model(counter: counter)
        let id = try await seed(store, body: comic)

        await model.open(id)
        await waitForImageWords(model)

        #expect(counter.calls == [[URL(string: "https://licherally.com/img/comics/pg6.png")!]])
        #expect(model.estimate(speed: 250)?.words == 6 + 40)
        // Turning the setting off drops them at once, without a recount.
        #expect(model.estimate(speed: 250, includingImageText: false)?.words == 6)
    }

    @Test("Reopening the same comic does not read its images again")
    func reopeningDoesNotRecount() async throws {
        let counter = StubCounter(words: 40)
        let (store, model) = try model(counter: counter)
        let id = try await seed(store, body: comic)

        await model.open(id)
        await waitForImageWords(model)
        await model.open(id)

        #expect(counter.calls.count == 1)
        #expect(model.imageWordCount == 40)
    }

    @Test("With the setting off, no image is fetched")
    func settingOffFetchesNothing() async throws {
        let counter = StubCounter(words: 40)
        let (store, model) = try model(counter: counter, enabled: { false })
        let id = try await seed(store, body: comic)

        await model.open(id)
        try await Task.sleep(for: .milliseconds(100))

        #expect(counter.calls.isEmpty)
        #expect(model.imageWordCount == nil)
        #expect(model.estimate(speed: 250)?.words == 6)
    }

    @Test("An ordinary article's photo is not read")
    func ordinaryArticlesAreNotRead() async throws {
        let counter = StubCounter(words: 40)
        let (store, model) = try model(counter: counter)
        let prose = String(repeating: "<p>a paragraph of an ordinary article here</p>", count: 40)
        let id = try await seed(store, body: prose + #"<img src="https://example.com/photo.jpg">"#)

        await model.open(id)
        try await Task.sleep(for: .milliseconds(100))

        #expect(counter.calls.isEmpty)
        #expect(model.imageWordCount == nil)
    }
}

/// Draws lines of black text on white and encodes the result as PNG.
private enum ImageFixture {

    struct RenderFailed: Error {}

    static func png(lines: [String], width: Int = 1_400, lineHeight: Int = 110) throws -> Data {
        let height = lineHeight * (lines.count + 1)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw RenderFailed() }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, CGFloat(lineHeight) * 0.6, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        for (index, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            context.textPosition = CGPoint(x: 40, y: height - (index + 1) * lineHeight)
            CTLineDraw(line, context)
        }

        guard let image = context.makeImage() else { throw RenderFailed() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        else { throw RenderFailed() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderFailed() }
        return data as Data
    }
}
