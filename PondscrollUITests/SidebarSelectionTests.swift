//
//  SidebarSelectionTests.swift
//  PondscrollUITests
//

import ImageIO
import XCTest

/// The selected sidebar row's contrast, measured from its pixels (#129).
///
/// The accessibility audit can't guard this. It passed in Pondping with the
/// count at 1.2:1, because contrast under the iPad's glass sidebar is exempt.
///
/// Skips on iPhone, where a selected row is covered by Pane 2 at once.
nonisolated final class SidebarSelectionTests: XCTestCase {

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testTheFocusedSelectionIsReadableInLight() throws { try check(theme: "Light") }

    @MainActor
    func testTheFocusedSelectionIsReadableInDark() throws { try check(theme: "Dark") }

    @MainActor
    private func check(theme: String) throws {
        try XCTSkipIf(UITest.isCompact, "an iPhone never shows a focused selection")
        let app = UITest.launch(UITest.seeded)
        XCTAssertTrue(UITest.chooseTheme(theme, in: app))

        let category = "user/-/label/News & Analysis"
        // The chevron is an element of its own. A feed's icon is part of its row,
        // except on the Mac, whose screenshot of the row starts after it.
        #if os(macOS)
        let feedPieces = 2
        #else
        let feedPieces = 3
        #endif
        let rows = [
            ("Unread", "sidebar.row.all", [("sidebar.row.all", 2)]),
            ("Category", "sidebar.category.\(category)",
             [("sidebar.category.\(category)", 2), ("sidebar.disclosure.\(category)", 1)]),
            ("Feed", "sidebar.feed.feed/1", [("sidebar.feed.feed/1", feedPieces)]),
        ]
        for (name, target, elements) in rows {
            let row = UITest.element(target, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 10), "\(target) never appeared")
            row.tapOrClick()
            // The selection fades in.
            RunLoop.current.run(until: .now.addingTimeInterval(1))
            for (identifier, pieces) in elements {
                let element = UITest.element(identifier, in: app)
                let screenshot = element.screenshot()
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = "\(theme)-\(name)-\(pieces)"
                attachment.lifetime = .keepAlways
                add(attachment)

                let drawn = try XCTUnwrap(RowPixels(png: screenshot.pngRepresentation))
                let contrasts = drawn.pieceContrasts(widthInPoints: element.frame.width)
                print("[UITest] \(theme) \(identifier): background \(drawn.background), \(contrasts)")
                // Or it measured the grey selection, which was never the problem.
                XCTAssertGreaterThan(drawn.background.max()! - drawn.background.min()!, 100,
                                     "\(theme) \(identifier) isn't on the focused selection: \(drawn.background)")
                XCTAssertEqual(contrasts.count, pieces, "\(theme) \(identifier): \(contrasts)")
                // The icon has a tile of its own, so it isn't on the fill.
                for contrast in contrasts.dropFirst(pieces == 3 ? 1 : 0) {
                    XCTAssertGreaterThanOrEqual(contrast, 4.5, "\(theme) \(identifier): \(contrasts)")
                }
            }
        }
    }
}

/// A row's screenshot in sRGB, split into the pieces drawn on it.
private struct RowPixels {
    private let pixels: [UInt8]
    private let width: Int
    private let height: Int
    /// The commonest colour, 0 to 255.
    let background: [Int]

    nonisolated init?(png: Data) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var counts: [[Int]: Int] = [:]
        for index in stride(from: 0, to: pixels.count, by: 4) {
            counts[pixels[index..<index + 3].map(Int.init), default: 0] += 1
        }
        self.pixels = pixels
        self.width = width
        self.height = height
        background = counts.max { $0.value < $1.value }?.key ?? [0, 0, 0]
    }

    /// The best contrast in each piece, left to right. A piece is a run of
    /// columns with something drawn in them. Runs closer than seven points are one
    /// piece: the words of a title, not the gap between an icon and a title.
    ///
    /// Only the middle half of the height, a little in from the sides, to keep
    /// clear of anything past the selection's edge.
    nonisolated func pieceContrasts(widthInPoints: Double) -> [Double] {
        let base = Self.luminance(background)
        let gap = Int(7 * Double(width) / widthInPoints)
        var pieces: [Double] = []
        var lastInk = -height
        for x in height / 8..<width - height / 8 {
            let best = (height / 4..<height * 3 / 4).map { y in
                let index = (y * width + x) * 4
                let luminance = Self.luminance(pixels[index..<index + 3].map(Int.init))
                return (max(luminance, base) + 0.05) / (min(luminance, base) + 0.05)
            }.max() ?? 1
            guard best > 1.1 else { continue }
            if x - lastInk > gap {
                pieces.append(best)
            } else {
                pieces[pieces.count - 1] = max(pieces[pieces.count - 1], best)
            }
            lastInk = x
        }
        return pieces
    }

    /// WCAG's relative luminance.
    private nonisolated static func luminance(_ color: [Int]) -> Double {
        let linear = color.map { component in
            let value = Double(component) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}
