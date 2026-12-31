//
//  FeedIconView.swift
//  Pondscroll
//

import SwiftUI
import ImageIO

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// What to draw where a feed's favicon goes.
///
/// A separate value from the view so the fallback rule is testable without
/// rendering anything. The dev instance has no favicon-less feed, so this is
/// the only coverage that case gets — see the synthetic fixtures in
/// `FeedIconTests`.
nonisolated enum FeedIcon: Equatable {
    case image(Data)
    /// No icon URL, a download that never succeeded, or bytes that don't decode.
    case fallback

    /// Decides from the cached bytes alone.
    ///
    /// Undecodable bytes fall back rather than rendering an empty square. That
    /// isn't hypothetical belt-and-braces: `FaviconLoader` sniffs before it
    /// writes, but bytes already on disk were written by whatever build cached
    /// them, and the platform image decoders disagree at the edges.
    static func resolve(_ data: Data?) -> FeedIcon {
        guard let data, !data.isEmpty, decodes(data) else { return .fallback }
        return .image(data)
    }

    private static func decodes(_ data: Data) -> Bool {
        #if canImport(UIKit)
        UIImage(data: data) != nil
        #elseif canImport(AppKit)
        NSImage(data: data) != nil
        #else
        false
        #endif
    }
}

/// Favicons decoded once, at the size they're drawn.
///
/// Every row that scrolls into view, in both panes, draws one, and decoding the
/// cached bytes in `body` cost 0.3–0.4 ms a row against ~0 for a ready image —
/// a real share of an 8.3 ms frame on a fast fling (issue #93). Icons up to
/// `FaviconLoader.maxBytes` are accepted, so the stored image is a thumbnail at
/// `Metrics.faviconSize`, not the source.
///
/// Keyed on the bytes themselves rather than the feed id, so nothing has to
/// remember to invalidate it: a backfill that writes new bytes is a new key,
/// and the old entry is simply never asked for again. `removeAll()` exists for
/// the cache clear, which shouldn't leave the old account's icons resident.
/// The fallback outcome is cached too, so bytes that don't decode are tried
/// once rather than once per row.
@MainActor
final class FeedIconCache {

    static let shared = FeedIconCache()

    /// Far more than anyone subscribes to. Only reached by bytes churning, so
    /// starting over is as good an eviction policy as any.
    static let limit = 1_000

    private struct Key: Hashable {
        let data: Data
        let pixelSize: Int
    }

    /// Nil is a cached `.fallback`.
    private var images: [Key: Image?] = [:]

    var count: Int { images.count }

    /// The image to draw for these bytes, or nil for the fallback glyph.
    func image(for data: Data?, scale: CGFloat) -> Image? {
        guard let data else { return nil }
        // network-rule: a constant times the display's scale.
        let pixelSize = Int((Metrics.faviconSize * scale).rounded(.up))
        let key = Key(data: data, pixelSize: pixelSize)
        if let cached = images[key] { return cached }

        if images.count >= Self.limit { images.removeAll() }
        let image = Self.decode(data, pixelSize: pixelSize, scale: scale)
        images[key] = image
        return image
    }

    func removeAll() {
        images.removeAll()
    }

    /// `FeedIcon.resolve` stays the rule for what falls back; this only decides
    /// how a decodable icon is drawn.
    private static func decode(_ data: Data, pixelSize: Int, scale: CGFloat) -> Image? {
        guard case .image(let data) = FeedIcon.resolve(data) else { return nil }
        if let thumbnail = thumbnail(data, pixelSize: pixelSize) {
            return Image(decorative: thumbnail, scale: scale)
        }
        // The platform decoder took it and ImageIO's thumbnailer didn't. Draw
        // it full size rather than falling back on an icon that decodes.
        #if canImport(UIKit)
        return UIImage(data: data).map(Image.init(uiImage:))
        #elseif canImport(AppKit)
        return NSImage(data: data).map(Image.init(nsImage:))
        #else
        return nil
        #endif
    }

    /// Downsampled through ImageIO, which both platforms share. The primary
    /// image rather than the first: an ICO lists its sizes smallest first, and
    /// the primary is the one `UIImage(data:)` would have drawn.
    nonisolated static func thumbnail(_ data: Data, pixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(
            source,
            CGImageSourceGetPrimaryImageIndex(source),
            options as CFDictionary
        )
    }
}

/// A feed's favicon at sidebar size, with a glyph where there's no icon.
struct FeedIconView: View {
    let iconData: Data?

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let image = FeedIconCache.shared.image(for: iconData, scale: displayScale) {
                image
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .accessibilityIdentifier("feed.icon.image")
            } else {
                RoundedRectangle(cornerRadius: Metrics.cornerRadius)
                    .fill(Palette.selection)
                    .overlay {
                        Image(systemName: "dot.radiowaves.up.forward")
                            .font(.system(size: Metrics.faviconSize * 0.55))
                            .foregroundStyle(Palette.secondaryText)
                    }
                    .accessibilityIdentifier("feed.icon.fallback")
            }
        }
        .frame(width: Metrics.faviconSize, height: Metrics.faviconSize)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius))
        .accessibilityHidden(true)
    }
}
