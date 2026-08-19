//
//  ReadabilityLibraryTests.swift
//  PondscrollTests
//

import CryptoKit
import Testing
import Foundation
@testable import Pondscroll

/// The Readability updater.
///
/// This is the one place in the app that downloads and then *executes* remote
/// JavaScript, so the tests that matter most are the ones about refusing: a
/// digest that doesn't match, a truncated body, a server error. In every one of
/// them the active version has to come out unchanged.
@Suite("Readability library", .serialized)
struct ReadabilityLibraryTests {

    nonisolated static let script = "function Readability(){}\n"
    nonisolated static var scriptData: Data { Data(script.utf8) }
    nonisolated static var scriptDigest: String {
        Data(SHA256.hash(data: scriptData)).base64EncodedString()
    }

    private func release(
        _ version: String,
        digest: String? = nil
    ) -> ReadabilityRelease {
        ReadabilityRelease(
            version: version,
            sha256: digest ?? Self.scriptDigest,
            scriptURL: URL(string: "https://cdn.example.com/\(version)/Readability.js")!
        )
    }

    private func scratchDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("readability-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func library(
        catalogue: any ReadabilityCataloguing,
        directory: URL
    ) -> ReadabilityLibrary {
        ReadabilityLibrary(
            catalogue: catalogue,
            session: StubURLProtocol.makeSession(),
            directory: directory
        )
    }

    // MARK: - The bundled floor

    @Test("The bundled copy is present and is what a fresh install runs")
    func bundledFloor() async throws {
        let library = library(catalogue: FakeReadabilityCatalogue(release("9.9.9")),
                              directory: scratchDirectory())

        let status = await library.status
        #expect(status.isBundled)
        #expect(status.displayVersion == ReadabilityLibrary.bundledVersion)
        #expect(!status.canRollBack)

        // The real Readability, out of the app bundle — not a stub. If this is
        // ever missing the extractor has nothing to inject.
        let text = try await library.script()
        #expect(text.contains("function Readability"))
        #expect(text.count > 50_000)
    }

    // MARK: - Version comparison

    /// String comparison gets `0.10.0` versus `0.9.0` backwards, which would
    /// offer a downgrade as an update.
    @Test("Versions compare numerically, component by component", arguments: [
        ("0.10.0", "0.9.0", true),
        ("0.9.0", "0.10.0", false),
        ("0.6.0", "0.6.0", false),
        ("1.0", "0.99.99", true),
        ("0.6.1", "0.6", true),
    ])
    func versionOrdering(_ candidate: String, _ current: String, _ expected: Bool) {
        #expect(ReadabilityLibrary.isNewer(candidate, than: current) == expected)
    }

    @Test("A check that finds nothing newer than the bundled copy returns nil")
    func noUpdateAvailable() async throws {
        let library = library(
            catalogue: FakeReadabilityCatalogue(release(ReadabilityLibrary.bundledVersion)),
            directory: scratchDirectory()
        )
        #expect(try await library.checkForUpdate() == nil)
    }

    @Test("A newer version is offered")
    func updateAvailable() async throws {
        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: scratchDirectory())
        #expect(try await library.checkForUpdate()?.version == "99.0.0")
    }

    // MARK: - Installing

    @Test("A matching digest installs, and the script served is the one downloaded")
    func installsAVerifiedDownload() async throws {
        StubURLProtocol.install { _ in .ok(Self.scriptData) }
        defer { StubURLProtocol.reset() }

        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: scratchDirectory())
        try await library.install(release("99.0.0"))

        let status = await library.status
        #expect(status.activeVersion == "99.0.0")
        #expect(status.previousVersion == nil)
        #expect(status.canRollBack)
        #expect(try await library.script() == Self.script)
    }

    @Test("A mismatched digest is refused and changes nothing")
    func refusesAMismatchedDigest() async throws {
        StubURLProtocol.install { _ in .ok(Self.scriptData) }
        defer { StubURLProtocol.reset() }

        let directory = scratchDirectory()
        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: directory)

        let bogus = release("99.0.0", digest: "not-the-right-digest")
        await #expect(throws: (any Error).self) { try await library.install(bogus) }

        // Still on the floor, and nothing was written on the way to refusing.
        let status = await library.status
        #expect(status.isBundled)
        #expect(!FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("99.0.0/Readability.js").path
        ))
    }

    /// The realistic corruption: a proxy or a CDN error page truncating the body
    /// while still answering 200.
    @Test("A truncated download leaves the active version untouched")
    func refusesATruncatedDownload() async throws {
        StubURLProtocol.install { _ in .ok(Self.scriptData) }
        defer { StubURLProtocol.reset() }

        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: scratchDirectory())
        try await library.install(release("99.0.0"))

        StubURLProtocol.install { _ in .ok(Data(Self.script.prefix(10).utf8)) }
        await #expect(throws: (any Error).self) {
            try await library.install(self.release("99.1.0"))
        }

        let status = await library.status
        #expect(status.activeVersion == "99.0.0")
        // The rollback target didn't move either — a refused install must not
        // consume the one step back the user has.
        #expect(status.previousVersion == nil)
        #expect(try await library.script() == Self.script)
    }

    @Test("A server error during download is surfaced, not installed")
    func refusesAnHTTPFailure() async throws {
        StubURLProtocol.install { _ in .status(503, "unavailable") }
        defer { StubURLProtocol.reset() }

        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: scratchDirectory())
        await #expect(throws: ReadabilityUpdateError.httpFailure(status: 503)) {
            try await library.install(self.release("99.0.0"))
        }
        #expect(await library.status.isBundled)
    }

    // MARK: - Rollback

    @Test("Rollback restores the version the last install replaced")
    func rollsBackToThePrevious() async throws {
        let second = "second version\n"
        StubURLProtocol.install { _ in .ok(Self.scriptData) }
        defer { StubURLProtocol.reset() }

        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: scratchDirectory())
        try await library.install(release("99.0.0"))

        StubURLProtocol.install { _ in .ok(Data(second.utf8)) }
        let digest = Data(SHA256.hash(data: Data(second.utf8))).base64EncodedString()
        try await library.install(release("99.1.0", digest: digest))
        #expect(try await library.script() == second)

        let rolled = try await library.rollBack()
        #expect(rolled.activeVersion == "99.0.0")
        #expect(try await library.script() == Self.script)
    }

    /// Always available, which is what makes the bundled copy a floor rather
    /// than just a default.
    @Test("Rollback from the only installed version lands on bundled")
    func rollsBackToBundled() async throws {
        StubURLProtocol.install { _ in .ok(Self.scriptData) }
        defer { StubURLProtocol.reset() }

        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: scratchDirectory())
        try await library.install(release("99.0.0"))

        let rolled = try await library.rollBack()
        #expect(rolled.isBundled)
        #expect(!rolled.canRollBack)
        #expect(try await library.script().contains("function Readability"))
    }

    @Test("Rolling back from bundled is refused rather than silently doing nothing")
    func cannotRollBackPastTheFloor() async throws {
        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: scratchDirectory())
        await #expect(throws: ReadabilityUpdateError.nothingToRollBackTo) {
            _ = try await library.rollBack()
        }
    }

    // MARK: - Persistence

    @Test("The active version survives a relaunch")
    func manifestSurvivesRelaunch() async throws {
        StubURLProtocol.install { _ in .ok(Self.scriptData) }
        defer { StubURLProtocol.reset() }

        let directory = scratchDirectory()
        let first = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                            directory: directory)
        try await first.install(release("99.0.0"))

        // A second library over the same directory is what the next launch does.
        let second = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                             directory: directory)
        #expect(await second.status.activeVersion == "99.0.0")
        #expect(try await second.script() == Self.script)
    }

    @Test("A version that isn't one is not built into a path", arguments: [
        "../../../../tmp/evil",
        "..",
        ".",
        ".ssh",
        "0.6.0/../../evil",
        "0.6.0 ",
        "",
        "-rf",
        "+0.6.0",
    ])
    func refusesTraversingVersion(_ version: String) {
        // `..` is the one worth spelling out: every character in it is in the
        // obvious `[0-9A-Za-z.+-]` set, so a charset check alone still walks out
        // of the directory. The first character has to be alphanumeric.
        #expect(!ReadabilityLibrary.isValidVersion(version))
    }

    @Test("Real version strings still pass", arguments: [
        "0.6.0", "1.0.0-rc.1+build.2", "10.0.0", "2024.1.0-beta",
    ])
    func acceptsPublishedVersions(_ version: String) {
        #expect(ReadabilityLibrary.isValidVersion(version))
    }

    /// Anything able to write the container can write `manifest.json`, and the
    /// name in it chooses which file is read and injected as JavaScript.
    @Test("A manifest naming a traversing version serves bundled instead")
    func traversingManifestFallsBackToBundled() async throws {
        let directory = scratchDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A readable script really does sit at the traversal target, so a
        // fallback here cannot be an accident of the file being absent.
        let planted = directory.deletingLastPathComponent()
            .appendingPathComponent("planted", isDirectory: true)
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try "window.stolen = 1\n".write(
            to: planted.appendingPathComponent("Readability.js"),
            atomically: true,
            encoding: .utf8
        )
        let escape = "../planted"
        try #"{"active":"\#(escape)"}"#.write(
            to: directory.appendingPathComponent("manifest.json"),
            atomically: true,
            encoding: .utf8
        )

        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: directory)

        #expect(try await library.script().contains("function Readability"))
        // And it is not reported as the running engine either: the Settings row
        // would otherwise name the attacker's string, and rollback would offer
        // to move to it.
        #expect(await library.status.activeVersion == nil)
    }

    /// The floor's other job: a downloaded version that vanishes underneath the
    /// app degrades to bundled rather than breaking extraction.
    @Test("A missing installed file falls back to the bundled copy")
    func missingFileFallsBackToBundled() async throws {
        StubURLProtocol.install { _ in .ok(Self.scriptData) }
        defer { StubURLProtocol.reset() }

        let directory = scratchDirectory()
        let library = library(catalogue: FakeReadabilityCatalogue(release("99.0.0")),
                              directory: directory)
        try await library.install(release("99.0.0"))

        try FileManager.default.removeItem(
            at: directory.appendingPathComponent("99.0.0/Readability.js")
        )
        #expect(try await library.script().contains("function Readability"))
    }
}

/// The jsDelivr catalogue, against responses recorded from the real endpoints.
///
/// The plan named the GitHub releases API. `mozilla/readability` publishes no
/// GitHub releases at all — `releases/latest` answers 404 and every tag carries
/// zero assets — so there is no release asset to pin. jsDelivr has the shape the
/// plan actually wanted: one host declares a SHA-256 per published file, a
/// different host serves the bytes.
@Suite("jsDelivr catalogue", .serialized)
struct JSDelivrCatalogueTests {

    @Test("The latest tag and its file digest are read from two responses")
    func readsTheLatestRelease() async throws {
        // Ordered rather than routed on the URL: the package and version
        // endpoints differ only by an `@`, which arrives percent-encoded.
        StubURLProtocol.installSequence([
            .ok(Fixture.data("jsdelivr-package")),
            .ok(Fixture.data("jsdelivr-version")),
        ])
        defer { StubURLProtocol.reset() }

        let release = try await JSDelivrReadabilityCatalogue(
            session: StubURLProtocol.makeSession()
        ).latestRelease()

        #expect(release.version == "0.6.0")
        // Recorded from data.jsdelivr.com, and verified by hand against
        // `openssl dgst -sha256` of what cdn.jsdelivr.net serves.
        #expect(release.sha256 == "NNyrPQgy0AGfApkO7WthJOAp6MMrnwxvJVBUT/jf8XQ=")
        #expect(release.scriptURL.host() == "cdn.jsdelivr.net")
        #expect(release.scriptURL.path.hasSuffix("Readability.js"))
    }

    @Test("A version publishing no Readability.js is refused rather than guessed at")
    func refusesAVersionWithoutTheScript() async throws {
        StubURLProtocol.installSequence([
            .ok(Fixture.data("jsdelivr-package")),
            .ok(#"{"files":[{"type":"file","name":"index.js","hash":"x"}]}"#),
        ])
        defer { StubURLProtocol.reset() }

        await #expect(throws: ReadabilityUpdateError.scriptNotPublished("0.6.0")) {
            try await JSDelivrReadabilityCatalogue(
                session: StubURLProtocol.makeSession()
            ).latestRelease()
        }
    }

    @Test("A response that isn't the expected shape is a readable failure")
    func refusesMalformedMetadata() async throws {
        StubURLProtocol.install { _ in .ok("{}") }
        defer { StubURLProtocol.reset() }

        await #expect(throws: (any Error).self) {
            try await JSDelivrReadabilityCatalogue(
                session: StubURLProtocol.makeSession()
            ).latestRelease()
        }
    }
}
