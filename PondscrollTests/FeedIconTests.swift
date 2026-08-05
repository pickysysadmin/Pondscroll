//
//  FeedIconTests.swift
//  PondscrollTests
//

import Testing
import Foundation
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
