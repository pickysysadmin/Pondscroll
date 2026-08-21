//
//  StreamID.swift
//  Pondscroll
//

import Foundation

/// A GReader stream identifier — the `s`, `xt` and `a`/`r` parameter values.
///
/// Held raw and unencoded. Percent-encoding happens once, at request build time
/// in `GReaderEndpoint`, so a category name containing `&` or a space survives
/// exactly one round of escaping rather than zero or two.
nonisolated struct StreamID: Hashable, Sendable, RawRepresentable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    // MARK: System streams

    /// Everything subscribed, read or not. The default scope for a pull.
    static let readingList = StreamID("user/-/state/com.google/reading-list")

    /// Read state. Used as `xt=` to exclude read items and as `a=`/`r=` to change them.
    static let read = StreamID("user/-/state/com.google/read")

    /// Starred. Pondscroll doesn't surface stars, but sync must not clobber them.
    static let starred = StreamID("user/-/state/com.google/starred")

    // MARK: Constructors

    /// A single feed. Accepts either `"2"` or `"feed/2"` so callers can pass a
    /// server-supplied id straight through without checking which form it's in.
    static func feed(_ id: String) -> StreamID {
        StreamID(id.hasPrefix("feed/") ? id : "feed/\(id)")
    }

    /// A FreshRSS category, by its display name. The name goes in raw — see the
    /// note above about encoding.
    static func category(_ name: String) -> StreamID {
        StreamID(name.hasPrefix("user/-/label/") ? name : "user/-/label/\(name)")
    }

    // MARK: Inspection

    var isFeed: Bool { rawValue.hasPrefix("feed/") }
    var isCategory: Bool { rawValue.hasPrefix("user/-/label/") }

    /// The display name of a category stream, or `nil` for anything else.
    var categoryName: String? {
        isCategory ? String(rawValue.dropFirst("user/-/label/".count)) : nil
    }
}

/// Conversion between the two shapes GReader uses for the same item.
///
/// `stream/items/ids` returns decimal (`"1785885508354392"`), while
/// `stream/items/contents` returns the long form
/// (`"tag:google.com,2005:reader/item/00065840df55c158"`). Diffing server ids
/// against the local cache is only correct if both sides agree on one form, so
/// the app stores the long form everywhere and converts on the way in.
nonisolated enum ItemIdentifier {
    static let longPrefix = "tag:google.com,2005:reader/item/"

    /// `"1785885508354392"` → `"tag:google.com,2005:reader/item/00065840df55c158"`.
    ///
    /// The hex is a zero-padded 16-digit two's-complement 64-bit value, so
    /// negative ids (which FreshRSS doesn't mint but Reader once did) round-trip.
    static func long(fromDecimal decimal: String) -> String? {
        guard let signed = Int64(decimal) else { return nil }
        let hex = String(UInt64(bitPattern: signed), radix: 16)
        return longPrefix + String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// The inverse of `long(fromDecimal:)`.
    static func decimal(fromLong long: String) -> String? {
        guard long.hasPrefix(longPrefix) else { return nil }
        let hex = String(long.dropFirst(longPrefix.count))
        guard let unsigned = UInt64(hex, radix: 16) else { return nil }
        return String(Int64(bitPattern: unsigned))
    }

    /// Normalizes either form to the long form the app stores.
    ///
    /// **A long-form id is re-derived, not trusted.** The prefix says which
    /// shape an id is in; it says nothing about how that shape is spelled, and
    /// `long(fromDecimal:)` produces exactly one spelling — zero-padded to 16
    /// digits, lowercase. A server that answers `stream/items/contents` with
    /// `…/item/65840df55c158` or `…/item/00065840DF55C158` means the same item
    /// as the decimal id `stream/items/ids` gives for it, but passing that
    /// through verbatim would store it under a key the ids path can never
    /// produce.
    ///
    /// Nothing would look broken. `reconcile` would find the article absent
    /// from the server's unread set and mark it read on arrival, and
    /// `existingIDs(among:)` would never match, so every body would re-download
    /// on every sync forever. `discardedIDs` wouldn't fire either — it counts
    /// ids-endpoint strings that fail `Int64()`, so a contents-endpoint
    /// off-spelling never reaches it.
    ///
    /// No shipping server mints one (FreshRSS `dec2hex`, Miniflux `%016x` and
    /// CommaFeed `String.format("%016x", …)` are all canonical), which is why
    /// this survived as a note through two audits. Round-tripping through the
    /// decimal form costs two lines and removes the class.
    static func canonical(_ id: String) -> String? {
        guard id.hasPrefix(longPrefix) else { return long(fromDecimal: id) }
        guard let decimal = decimal(fromLong: id) else { return nil }
        return long(fromDecimal: decimal)
    }
}
