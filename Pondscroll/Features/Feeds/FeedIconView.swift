//
//  FeedIconView.swift
//  Pondscroll
//

import SwiftUI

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

/// A feed's favicon at sidebar size, with a glyph where there's no icon.
struct FeedIconView: View {
    let iconData: Data?

    var body: some View {
        Group {
            switch FeedIcon.resolve(iconData) {
            case .image(let data):
                platformImage(data)?
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .accessibilityIdentifier("feed.icon.image")
            case .fallback:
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

    /// SwiftUI has no cross-platform `Image(data:)`, so it goes through the
    /// platform image type — the same shape `Color.adaptive` uses.
    private func platformImage(_ data: Data) -> Image? {
        #if canImport(UIKit)
        UIImage(data: data).map(Image.init(uiImage:))
        #elseif canImport(AppKit)
        NSImage(data: data).map(Image.init(nsImage:))
        #else
        nil
        #endif
    }
}
