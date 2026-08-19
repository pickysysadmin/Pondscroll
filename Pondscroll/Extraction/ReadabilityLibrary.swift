//
//  ReadabilityLibrary.swift
//  Pondscroll
//

import CryptoKit
import Foundation

/// One publishable build of Mozilla Readability, as the catalogue describes it.
///
/// `sha256` is the digest the *metadata* host declares, and `scriptURL` points at
/// the *content* host. Keeping them apart is the whole point: verifying a file
/// against a digest that arrived in the same response would only prove the file
/// wasn't corrupted in transit.
nonisolated struct ReadabilityRelease: Sendable, Equatable {
    let version: String
    /// Base64, the form jsDelivr publishes and the form `SHA256.hash` is encoded
    /// into for comparison. Compared as a string so neither side has to agree on
    /// byte ordering.
    let sha256: String
    let scriptURL: URL
}

/// What the library is running right now.
nonisolated struct ReadabilityStatus: Sendable, Equatable {
    /// Nil when the bundled copy is active.
    let activeVersion: String?
    /// What a rollback would go back to. Nil means the bundled floor.
    let previousVersion: String?
    let bundledVersion: String

    var displayVersion: String { activeVersion ?? bundledVersion }
    var isBundled: Bool { activeVersion == nil }
    /// Rollback is offered whenever something other than the floor is active —
    /// the floor itself is always reachable, which is what makes it a floor.
    var canRollBack: Bool { activeVersion != nil }
}

nonisolated enum ReadabilityUpdateError: Error, Equatable {
    /// The download's digest didn't match what the catalogue declared. The
    /// active version is left exactly as it was.
    case digestMismatch(expected: String, actual: String)
    case httpFailure(status: Int)
    case malformedCatalogue(String)
    /// The catalogue offered no `Readability.js` for that version.
    case scriptNotPublished(String)
    case nothingToRollBackTo
    /// The bundled copy is missing from the app bundle, which is a build error
    /// rather than a runtime one — surfaced instead of crashing so a broken
    /// build doesn't take the reader down with it.
    case bundledScriptMissing
}

extension ReadabilityUpdateError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .digestMismatch:
            "The download didn't match its published checksum, so it was discarded."
        case .httpFailure(let status):
            "Couldn't reach the update service (HTTP \(status))."
        case .malformedCatalogue(let detail):
            "The update service sent something Pondscroll couldn't read: \(detail)"
        case .scriptNotPublished(let version):
            "Version \(version) doesn't publish Readability.js."
        case .nothingToRollBackTo:
            "Pondscroll is already using the bundled extractor."
        case .bundledScriptMissing:
            "The bundled extractor is missing from this build."
        }
    }
}

// MARK: - Catalogue

/// Where the app learns which versions exist and what each one should hash to.
///
/// A protocol so the updater's tests never touch the network, and so the source
/// can be replaced without reopening the install path — which is the part that
/// has to stay conservative.
nonisolated protocol ReadabilityCataloguing: Sendable {
    func latestRelease() async throws -> ReadabilityRelease
}

/// jsDelivr, in two requests.
///
/// **Why not the GitHub releases API, which the plan named.** `mozilla/readability`
/// publishes no GitHub releases at all — `releases/latest` is a 404 and every tag
/// carries zero assets — so there is no release asset to pin or download. jsDelivr
/// has the shape the plan actually needs: `data.jsdelivr.com` lists versions *and*
/// declares a base64 SHA-256 for each published file, while `cdn.jsdelivr.net`
/// serves the bytes. Two hosts, so the digest is a claim made about the file
/// rather than a checksum computed over it.
nonisolated struct JSDelivrReadabilityCatalogue: ReadabilityCataloguing {

    static let packageMetadataURL =
        URL(string: "https://data.jsdelivr.com/v1/packages/npm/@mozilla/readability")!

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func latestRelease() async throws -> ReadabilityRelease {
        let package: PackageMetadata = try await get(Self.packageMetadataURL)
        let version = package.tags.latest
        // Checked before it is interpolated into either URL, not only before it
        // becomes a directory name: `URL(string:)` is happy to build a path with
        // `..` in it, and the install would then write under a name the library
        // cannot read back.
        guard ReadabilityLibrary.isValidVersion(version) else {
            throw ReadabilityUpdateError.malformedCatalogue("bad version \"\(version)\"")
        }

        guard let versionURL = URL(
            string: "https://data.jsdelivr.com/v1/packages/npm/@mozilla/readability@\(version)"
        ) else {
            throw ReadabilityUpdateError.malformedCatalogue("bad version \"\(version)\"")
        }

        let files: VersionMetadata = try await get(versionURL)
        guard let entry = files.files.first(where: { $0.name == ReadabilityLibrary.scriptFileName }),
              let hash = entry.hash else {
            throw ReadabilityUpdateError.scriptNotPublished(version)
        }

        guard let scriptURL = URL(
            string: "https://cdn.jsdelivr.net/npm/@mozilla/readability@\(version)/"
                + ReadabilityLibrary.scriptFileName
        ) else {
            throw ReadabilityUpdateError.malformedCatalogue("bad script URL for \(version)")
        }

        return ReadabilityRelease(version: version, sha256: hash, scriptURL: scriptURL)
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        let (data, response) = try await session.data(from: url)
        // `guard`, not `if let`: a response that isn't an `HTTPURLResponse` would
        // otherwise skip the status check and go straight to the decoder.
        guard let http = response as? HTTPURLResponse else {
            throw ReadabilityUpdateError.malformedCatalogue("the catalogue didn't answer with HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReadabilityUpdateError.httpFailure(status: http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ReadabilityUpdateError.malformedCatalogue(error.localizedDescription)
        }
    }

    private struct PackageMetadata: Decodable {
        struct Tags: Decodable { let latest: String }
        let tags: Tags
    }

    private struct VersionMetadata: Decodable {
        struct File: Decodable {
            let name: String
            /// Absent on directory entries, which is why it's optional rather
            /// than a decode failure for the whole listing.
            let hash: String?
        }
        let files: [File]
    }
}

// MARK: - Library

/// Owns the Readability script the extractor injects, and the manual updater
/// behind it.
///
/// **Updating is user-initiated and never automatic.** A launch-time fetch would
/// either block startup or swap the engine mid-session, leaving no way to tell
/// which version produced a bad extraction — and this is remote JavaScript that
/// runs against article HTML, which is worth keeping deliberate and auditable.
///
/// **The bundled copy is a permanent floor.** It ships in the app bundle, works
/// offline, is never deleted by an update, and rollback can always reach it.
///
/// An `actor` because it does file IO and network work that the reader must not
/// block on, and because an install and a `script()` read must not interleave.
actor ReadabilityLibrary {

    static let scriptFileName = "Readability.js"
    /// The version of the copy in `Resources/`. Bumping the bundled file without
    /// bumping this would report the wrong version forever, so they move together.
    static let bundledVersion = "0.6.0"

    private let catalogue: any ReadabilityCataloguing
    private let session: URLSession
    private let bundle: Bundle
    private let fileManager = FileManager.default
    /// Nil when no writable Application Support directory could be found — the
    /// library still serves the bundled floor, it just can't be updated.
    private let root: URL?

    private var manifest: Manifest

    init(
        catalogue: any ReadabilityCataloguing = JSDelivrReadabilityCatalogue(),
        session: URLSession = .shared,
        bundle: Bundle = .main,
        directory: URL? = nil
    ) {
        self.catalogue = catalogue
        self.session = session
        self.bundle = bundle
        self.root = directory ?? Self.defaultDirectory()
        self.manifest = Self.readManifest(at: self.root)
    }

    // MARK: Status

    var status: ReadabilityStatus {
        ReadabilityStatus(
            activeVersion: manifest.active,
            previousVersion: manifest.previous,
            bundledVersion: Self.bundledVersion
        )
    }

    /// The script the extractor injects.
    ///
    /// Falls back to the bundled copy whenever the active version's file can't
    /// be read — a half-deleted Application Support directory degrades to the
    /// floor rather than breaking extraction.
    func script() throws -> String {
        if let active = manifest.active,
           let url = scriptURL(forVersion: active),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        guard let url = bundle.url(forResource: "Readability", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw ReadabilityUpdateError.bundledScriptMissing
        }
        return text
    }

    // MARK: Updating

    /// Asks the catalogue what the newest published version is.
    ///
    /// Returns nil when the active version is already at least that new, which
    /// is what lets the Settings row say "up to date" without downloading
    /// anything.
    func checkForUpdate() async throws -> ReadabilityRelease? {
        let release = try await catalogue.latestRelease()
        let current = manifest.active ?? Self.bundledVersion
        guard Self.isNewer(release.version, than: current) else { return nil }
        return release
    }

    /// Downloads a release, verifies it, and makes it active.
    ///
    /// **Nothing is written until the digest matches.** The bytes are held in
    /// memory, hashed, and only then does anything reach disk — so a mismatched
    /// or truncated download leaves both the active version and the rollback
    /// target exactly as they were.
    func install(_ release: ReadabilityRelease) async throws {
        let (data, response) = try await session.data(from: release.scriptURL)
        // `guard`, not `if let`: the digest check below would catch a substituted
        // body anyway, but a non-HTTP response should not reach it having skipped
        // the status check.
        guard let http = response as? HTTPURLResponse else {
            throw ReadabilityUpdateError.malformedCatalogue("the download didn't answer with HTTP")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReadabilityUpdateError.httpFailure(status: http.statusCode)
        }

        let actual = Data(SHA256.hash(data: data)).base64EncodedString()
        guard actual == release.sha256 else {
            throw ReadabilityUpdateError.digestMismatch(expected: release.sha256, actual: actual)
        }

        guard let destination = scriptURL(forVersion: release.version) else {
            throw ReadabilityUpdateError.malformedCatalogue("no writable install directory")
        }
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: destination, options: .atomic)

        // The version being replaced becomes the rollback target. Replacing the
        // active version with itself would otherwise lose the real previous one.
        if manifest.active != release.version {
            manifest.previous = manifest.active
        }
        manifest.active = release.version
        writeManifest()
    }

    /// One step back: to the version this one replaced, or to the bundled floor.
    ///
    /// Returns the status after the move, so the Settings row doesn't have to
    /// ask again.
    @discardableResult
    func rollBack() throws -> ReadabilityStatus {
        guard manifest.active != nil else {
            throw ReadabilityUpdateError.nothingToRollBackTo
        }
        manifest.active = manifest.previous
        manifest.previous = nil
        writeManifest()
        return status
    }

    // MARK: Storage

    private func scriptURL(forVersion version: String) -> URL? {
        // The version is a *path component*, and it does not come from here: it
        // is read back out of `manifest.json` on disk, or handed over by the
        // catalogue. `appendingPathComponent` resolves what it is given, so an
        // unchecked one names any file on the container — both which script is
        // injected and where an install writes.
        guard Self.isValidVersion(version) else { return nil }
        return root?.appendingPathComponent(version, isDirectory: true)
            .appendingPathComponent(Self.scriptFileName)
    }

    /// Whether a version string is one this will build a path out of.
    ///
    /// Leading character has to be alphanumeric, which is the part that does the
    /// work: the obvious `^[0-9A-Za-z.+-]+$` matches `..` — every character in
    /// it is in the set — so a charset alone still traverses. Nothing legitimate
    /// starts with a dot, a plus or a dash, and a semver tag like `0.6.0` or
    /// `1.0.0-rc.1+build.2` passes as it is.
    nonisolated static func isValidVersion(_ version: String) -> Bool {
        guard let first = version.first, first.isASCII, first.isLetter || first.isNumber else {
            return false
        }
        return version.allSatisfy { character in
            guard character.isASCII else { return false }
            return character.isLetter || character.isNumber
                || character == "." || character == "+" || character == "-"
        }
    }

    private func writeManifest() {
        guard let root else { return }
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        try? data.write(to: root.appendingPathComponent(Self.manifestFileName), options: .atomic)
    }

    private static let manifestFileName = "manifest.json"

    private static func readManifest(at root: URL?) -> Manifest {
        guard let root,
              let data = try? Data(contentsOf: root.appendingPathComponent(manifestFileName)),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            return Manifest()
        }
        // Dropped here as well as at the path-building site, so a version that
        // could never be loaded also never reaches `status` — otherwise the
        // Settings row reports whatever string is in the file as the running
        // engine, and rollback offers to move to it.
        return Manifest(
            active: manifest.active.flatMap { isValidVersion($0) ? $0 : nil },
            previous: manifest.previous.flatMap { isValidVersion($0) ? $0 : nil }
        )
    }

    private static func defaultDirectory() -> URL? {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return support
            .appendingPathComponent("Pondscroll", isDirectory: true)
            .appendingPathComponent("Readability", isDirectory: true)
    }

    /// Which version is active and which one it replaced. Deliberately on disk
    /// beside the scripts rather than in `SettingsStoring`: which build is
    /// installed is a property of *this device's* file system, and mirroring it
    /// through iCloud would tell another device it was running a file it hasn't
    /// got.
    private struct Manifest: Codable {
        var active: String?
        var previous: String?
    }

    // MARK: Versions

    /// Numeric dotted comparison, so `0.10.0` beats `0.9.0` — which a string
    /// comparison gets backwards. Non-numeric components sort as 0, which makes
    /// a prerelease tag lose to its own release rather than winning.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let left = components(candidate)
        let right = components(current)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func components(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
    }
}
