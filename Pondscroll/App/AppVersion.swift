//
//  AppVersion.swift
//  Pondscroll
//

import Foundation

/// The marketing version and build number Xcode stamps into the bundle.
///
/// `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` are build settings, so the
/// only honest source for them at runtime is `Info.plist` — hard-coding a
/// version string in Swift is how a shipped build ends up claiming to be a
/// different one. Both keys are read through `describe(info:)` rather than
/// directly off `Bundle.main` so the formatting is testable without a bundle.
nonisolated enum AppVersion {

    /// `Info.plist`'s `CFBundleShortVersionString` — Xcode's `MARKETING_VERSION`.
    static let short = describeShort(info: Bundle.main.infoDictionary)

    /// `Info.plist`'s `CFBundleVersion` — Xcode's `CURRENT_PROJECT_VERSION`.
    static let build = describeBuild(info: Bundle.main.infoDictionary)

    /// The combined form the feedback email quotes: `1.0 (2)`.
    static let display = describe(info: Bundle.main.infoDictionary)

    /// The version alone, or `—` when the key is missing.
    ///
    /// A missing key means a broken build rather than a state worth reporting
    /// in detail, so this degrades to a placeholder instead of crashing the
    /// Settings screen it's drawn in.
    static func describeShort(info: [String: Any]?) -> String {
        string(info, "CFBundleShortVersionString") ?? "—"
    }

    /// The build alone, or `—` when the key is missing.
    static func describeBuild(info: [String: Any]?) -> String {
        string(info, "CFBundleVersion") ?? "—"
    }

    /// `1.0 (2)` when both keys are present; the version alone when only it is;
    /// `—` when neither is.
    ///
    /// The build number is parenthesised rather than joined with a dot because
    /// `1.0.2` reads as a third version component, which is the one thing this
    /// line exists to distinguish it from.
    static func describe(info: [String: Any]?) -> String {
        let short = string(info, "CFBundleShortVersionString")
        let build = string(info, "CFBundleVersion")

        switch (short, build) {
        case let (short?, build?): return "\(short) (\(build))"
        case let (short?, nil): return short
        case let (nil, build?): return "(\(build))"
        case (nil, nil): return "—"
        }
    }

    /// Non-empty strings only. A key present but blank is as useless as a key
    /// that isn't there, and treating them alike keeps `describe` from
    /// rendering `1.0 ()`.
    private static func string(_ info: [String: Any]?, _ key: String) -> String? {
        guard let value = info?[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
