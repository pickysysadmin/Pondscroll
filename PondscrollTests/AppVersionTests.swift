//
//  AppVersionTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

@Suite("App version stamp")
struct AppVersionTests {

    private static let complete: [String: Any] = [
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "2",
    ]

    @Test("Version and build render as 1.0 (2)")
    func bothKeysRender() {
        #expect(AppVersion.describe(info: Self.complete) == "1.0 (2)")
        #expect(AppVersion.describeShort(info: Self.complete) == "1.0")
        #expect(AppVersion.describeBuild(info: Self.complete) == "2")
    }

    @Test("A missing build leaves the version alone rather than empty parentheses")
    func missingBuild() {
        let info: [String: Any] = ["CFBundleShortVersionString": "1.0"]
        #expect(AppVersion.describe(info: info) == "1.0")
        #expect(AppVersion.describeBuild(info: info) == "—")
    }

    @Test("A blank key counts as missing")
    func blankKeysAreMissing() {
        // `GENERATE_INFOPLIST_FILE` will happily stamp an empty string in when a
        // build setting is cleared, and "1.0 ()" is worse than "1.0".
        let info: [String: Any] = [
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "   ",
        ]
        #expect(AppVersion.describe(info: info) == "1.0")
    }

    @Test("Neither key present degrades to a placeholder")
    func noKeys() {
        #expect(AppVersion.describe(info: [:]) == "—")
        #expect(AppVersion.describe(info: nil) == "—")
        #expect(AppVersion.describeShort(info: nil) == "—")
        #expect(AppVersion.describeBuild(info: nil) == "—")
    }

    @Test("A non-string value is ignored, not stringified")
    func wrongTypeIsIgnored() {
        // A number in Info.plist would otherwise print as "Optional(2)".
        let info: [String: Any] = [
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": 2,
        ]
        #expect(AppVersion.describe(info: info) == "1.0")
    }

    @Test("The real bundle carries both keys")
    func realBundleIsStamped() {
        // The app target sets MARKETING_VERSION and CURRENT_PROJECT_VERSION with
        // GENERATE_INFOPLIST_FILE, so a build that reaches the placeholder is a
        // misconfigured build.
        let info = Bundle(for: BundleMarker.self).infoDictionary
        #expect(AppVersion.describeShort(info: info) != "—")
        #expect(AppVersion.describeBuild(info: info) != "—")
    }
}

/// Only exists to name the app bundle from the test bundle — `Bundle.main` is
/// the test runner's, not Pondscroll's.
private final class BundleMarker {}
