//
//  ReaderSettings.swift
//  Pondscroll
//

import Foundation

/// Key-value persistence for user settings.
///
/// A protocol rather than `UserDefaults` directly for two reasons. Chunk 7 puts
/// every setting except credentials into `NSUbiquitousKeyValueStore` behind an
/// iCloud toggle; with this seam that is a second conformance and a swap in
/// `AppEnvironment.init`, not an edit to every call site. And a test can hold
/// values in memory instead of writing the real defaults, which a unit-test host
/// shares with whatever else has run.
nonisolated protocol SettingsStoring: Sendable {
    /// Nil when the key has never been written — distinct from a stored zero,
    /// which is why this isn't `UserDefaults`'s own `double(forKey:)`.
    func double(forKey key: String) -> Double?
    func string(forKey key: String) -> String?
    func setDouble(_ value: Double?, forKey key: String)
    func setString(_ value: String?, forKey key: String)
}

/// `@unchecked` because `UserDefaults` isn't marked `Sendable` even though it is
/// documented thread-safe. The alternative — dropping `Sendable` from the
/// protocol — would put the constraint on Chunk 7's iCloud conformance instead,
/// which is the one that genuinely gets touched from a notification callback.
nonisolated struct UserDefaultsSettingsStore: SettingsStoring, @unchecked Sendable {

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func double(forKey key: String) -> Double? {
        defaults.object(forKey: key) as? Double
    }

    func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func setDouble(_ value: Double?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    func setString(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// The settings the reader needs, brought forward from Chunk 7.
///
/// Chunk 6 has to persist body font size and family — the plan says they're
/// "persisted through the settings layer", and there is no settings layer yet.
/// This is the same call Chunk 4 made with `AccountView`: build the smallest
/// piece the running app needs, in the folder that owns it, and let the chunk
/// that owns the screen grow into it.
///
/// **What Chunk 7 does with this:** keeps the type and adds its remaining keys
/// (theme, retention days, service URLs, the AI system prompt), builds the
/// appearance section on top of `fontSize`/`fontFamily`/`reset()` as they stand,
/// and swaps `UserDefaultsSettingsStore` for an `NSUbiquitousKeyValueStore`
/// conformance under the iCloud toggle. The reader doesn't change for any of it.
///
/// Theme is deliberately **not** here. The reader's CSS follows
/// `\.colorScheme` from the SwiftUI environment, so Chunk 7's theme picker
/// becomes one `preferredColorScheme` on `RootView` and the web view follows
/// with no reader-side change at all.
@MainActor
@Observable
final class ReaderSettings {

    nonisolated static let defaultFontSize: Double = 17
    /// Small enough to be dense, large enough to be an accessibility setting in
    /// its own right. Dynamic Type scales the app's chrome; this scales the
    /// article body, which is rendered by WebKit and doesn't see it.
    nonisolated static let fontSizeRange: ClosedRange<Double> = 12...28
    nonisolated static let fontSizeStep: Double = 1

    private enum Key {
        static let fontSize = "ca.fizi.Pondscroll.reader.fontSize"
        static let fontFamily = "ca.fizi.Pondscroll.reader.fontFamily"
    }

    private let storage: any SettingsStoring

    /// Clamped on write, so a value read back from a future build with a wider
    /// range — or a slider bound directly to it — can't produce unreadable body
    /// text. The re-entrant assignment runs `didSet` again and persists the
    /// clamped value, which is the one worth keeping.
    var fontSize: Double = ReaderSettings.defaultFontSize {
        didSet {
            let clamped = Self.clamp(fontSize)
            guard clamped == fontSize else {
                fontSize = clamped
                return
            }
            storage.setDouble(fontSize, forKey: Key.fontSize)
        }
    }

    var fontFamily: ReaderFontFamily = .system {
        didSet { storage.setString(fontFamily.rawValue, forKey: Key.fontFamily) }
    }

    /// What the reader hands the web view.
    var typography: ReaderTypography {
        ReaderTypography(fontSize: fontSize, family: fontFamily)
    }

    var canIncreaseFontSize: Bool { fontSize < Self.fontSizeRange.upperBound }
    var canDecreaseFontSize: Bool { fontSize > Self.fontSizeRange.lowerBound }
    var isDefault: Bool {
        fontSize == Self.defaultFontSize && fontFamily == .system
    }

    init(storage: any SettingsStoring) {
        self.storage = storage
        // Property observers don't run during `init`, so reading stored values
        // here can't write them straight back out.
        if let stored = storage.double(forKey: Key.fontSize) {
            fontSize = Self.clamp(stored)
        }
        if let raw = storage.string(forKey: Key.fontFamily),
           let family = ReaderFontFamily(rawValue: raw) {
            fontFamily = family
        }
    }

    func increaseFontSize() {
        fontSize += Self.fontSizeStep
    }

    func decreaseFontSize() {
        fontSize -= Self.fontSizeStep
    }

    /// Back to the shipped defaults. Chunk 7's appearance section calls the same
    /// method from its own reset row.
    func reset() {
        fontSize = Self.defaultFontSize
        fontFamily = .system
    }

    nonisolated private static func clamp(_ size: Double) -> Double {
        min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }
}
