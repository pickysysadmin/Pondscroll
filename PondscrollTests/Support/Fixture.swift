//
//  Fixture.swift
//  PondscrollTests
//

import Foundation

/// Loads the recorded FreshRSS responses in `PondscrollTests/Fixtures/`.
///
/// Every fixture came off the real dev instance rather than being written by
/// hand, so the decoders are tested against what FreshRSS actually emits —
/// including quirks like `summary` in place of GReader's `content`.
nonisolated enum Fixture {

    /// `Bundle.module` doesn't exist outside SwiftPM, and Swift Testing has no
    /// test-case class to hang `Bundle(for:)` off, so an empty anchor class
    /// stands in.
    private final class Anchor {}

    static var bundle: Bundle { Bundle(for: Anchor.self) }

    static func data(_ name: String, extension ext: String = "json") -> Data {
        guard let url = bundle.url(forResource: name, withExtension: ext) else {
            fatalError("Missing fixture \(name).\(ext) — is it in the test target's resources?")
        }
        return try! Data(contentsOf: url)
    }

    static func text(_ name: String, extension ext: String = "txt") -> String {
        String(decoding: data(name, extension: ext), as: UTF8.self)
    }
}
