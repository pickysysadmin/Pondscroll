//
//  FeedIconTests.swift
//  PondscrollTests
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Pondscroll

@Suite("Feed icons — fallback and sniffing")
nonisolated struct FeedIconTests {

    /// The smallest valid PNG. Every dev-instance feed has a favicon, so the
    /// no-icon and bad-bytes cases have no live coverage at all — they exist
    /// only as the synthetic fixtures in this file and in `FaviconLoaderTests`.
    static let onePixelPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    )!

    // MARK: Fallback

    @Test("A feed with no cached bytes falls back")
    func nilDataFallsBack() {
        #expect(FeedIcon.resolve(nil) == .fallback)
    }

    @Test("Empty bytes fall back rather than drawing an empty square")
    func emptyDataFallsBack() {
        #expect(FeedIcon.resolve(Data()) == .fallback)
    }

    @Test("Bytes that don't decode as an image fall back")
    func undecodableDataFallsBack() {
        // Bytes already on disk were written by whatever build cached them, so
        // the view can't assume the loader's sniffing ran.
        #expect(FeedIcon.resolve(Data("<html>404</html>".utf8)) == .fallback)
    }

    @Test("A real image resolves to itself")
    func validImageResolves() {
        #expect(FeedIcon.resolve(Self.onePixelPNG) == .image(Self.onePixelPNG))
    }

    // MARK: Decode cache

    /// A square PNG of the given side, as an apple-touch-icon would be.
    static func png(side: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @MainActor
    @Test("No bytes and bad bytes both draw the fallback")
    func cacheFallsBack() {
        let cache = FeedIconCache()
        #expect(cache.image(for: nil, scale: 3) == nil)
        #expect(cache.image(for: Data(), scale: 3) == nil)
        #expect(cache.image(for: Data("<html>404</html>".utf8), scale: 3) == nil)
    }

    @MainActor
    @Test("Each set of bytes is decoded once, fallbacks included")
    func cacheDecodesOnce() {
        let cache = FeedIconCache()
        let bad = Data("<html>404</html>".utf8)

        #expect(cache.image(for: Self.onePixelPNG, scale: 3) != nil)
        #expect(cache.image(for: bad, scale: 3) == nil)
        #expect(cache.count == 2)

        // Every row of the same feed, and every rebuild of the same row.
        #expect(cache.image(for: Self.onePixelPNG, scale: 3) != nil)
        #expect(cache.image(for: bad, scale: 3) == nil)
        #expect(cache.count == 2)
    }

    @MainActor
    @Test("New bytes for a feed are a new entry, with no invalidation needed")
    func newBytesAreANewKey() throws {
        let cache = FeedIconCache()
        _ = cache.image(for: Self.onePixelPNG, scale: 3)
        _ = cache.image(for: try Self.png(side: 32), scale: 3)
        #expect(cache.count == 2)

        cache.removeAll()
        #expect(cache.count == 0)
    }

    @MainActor
    @Test("A different display scale is decoded at its own size")
    func scaleIsPartOfTheKey() {
        let cache = FeedIconCache()
        _ = cache.image(for: Self.onePixelPNG, scale: 2)
        _ = cache.image(for: Self.onePixelPNG, scale: 3)
        #expect(cache.count == 2)
    }

    @MainActor
    @Test("Reaching the limit starts over rather than growing without bound")
    func cacheIsBounded() {
        let cache = FeedIconCache()
        for index in 0..<FeedIconCache.limit {
            _ = cache.image(for: Data("not an image \(index)".utf8), scale: 1)
        }
        #expect(cache.count == FeedIconCache.limit)
        _ = cache.image(for: Self.onePixelPNG, scale: 1)
        #expect(cache.count == 1)
    }

    @Test("A large icon is stored at drawn size, not source size")
    func thumbnailIsDownsampled() throws {
        let thumbnail = try #require(FeedIconCache.thumbnail(try Self.png(side: 180), pixelSize: 60))
        #expect(thumbnail.width == 60)
        #expect(thumbnail.height == 60)
    }

    // MARK: Sniffing

    @Test("Known raster signatures are accepted", arguments: [
        ("PNG", [UInt8]([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])),
        ("JPEG", [UInt8]([0xFF, 0xD8, 0xFF, 0xE0])),
        ("GIF", Array("GIF89a".utf8)),
        ("ICO", [UInt8]([0x00, 0x00, 0x01, 0x00, 0x01, 0x00])),
        ("BMP", Array("BM\u{0}\u{0}".utf8)),
        ("WebP", Array("RIFF\u{0}\u{0}\u{0}\u{0}WEBP".utf8)),
    ])
    func acceptsImageSignatures(name: String, bytes: [UInt8]) {
        #expect(FaviconLoader.looksLikeImage(Data(bytes)), "\(name) should be accepted")
    }

    @Test("An HTML error page is not an image")
    func rejectsHTML() {
        // A favicon URL that 404s into a themed error page still answers 200.
        // Caching that body would leave the feed permanently iconless *and*
        // permanently considered fetched.
        #expect(!FaviconLoader.looksLikeImage(Data("<!DOCTYPE html><html>".utf8)))
    }

    @Test("SVG is rejected — no platform decoder reads it")
    func rejectsSVG() {
        #expect(!FaviconLoader.looksLikeImage(Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)))
    }

    @Test("Bytes shorter than any signature don't crash the sniff")
    func rejectsTruncatedData() {
        #expect(!FaviconLoader.looksLikeImage(Data([0x89])))
    }
}
