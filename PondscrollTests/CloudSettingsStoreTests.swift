//
//  CloudSettingsStoreTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The iCloud mirror: a second `SettingsStoring` behind the toggle, with no
/// call site aware of it.
///
/// The real `NSUbiquitousKeyValueStore` is a process singleton wired to the
/// app's iCloud container, so every test here runs against `FakeKeyValueStore`.
/// Live propagation between devices is a manual check, recorded in
/// `docs/notes/progress.md`.
@Suite("iCloud settings mirror")
@MainActor
struct CloudSettingsStoreTests {

    private struct Rig {
        let local = InMemorySettingsStore()
        let cloud = FakeKeyValueStore()
        let store: CloudBackedSettingsStore
        let settings: AppSettings

        init() {
            let local = self.local
            let store = CloudBackedSettingsStore(local: local, cloud: cloud)
            self.store = store
            self.settings = AppSettings(storage: store, cloud: store)
        }
    }

    @Test("With the toggle off, nothing reaches the key-value store")
    func disabledWritesLocallyOnly() {
        let rig = Rig()
        #expect(!rig.settings.isCloudSyncEnabled)

        rig.settings.fontSize = 22
        rig.settings.theme = .dark
        rig.settings.retentionPolicy = .oneWeek

        #expect(rig.cloud.writtenKeys.isEmpty)
        #expect(rig.local.double(forKey: AppSettings.Key.fontSize) == 22)
    }

    @Test("With the toggle on, every write lands in both stores")
    func enabledWritesToBoth() {
        let rig = Rig()
        rig.settings.isCloudSyncEnabled = true

        rig.settings.fontSize = 22
        rig.settings.theme = .dark
        rig.settings.retentionPolicy = .oneWeek
        rig.settings.setServiceURL("rss-ft.fizi.ca", for: .fiveFilters)

        #expect(rig.cloud.object(forKey: AppSettings.Key.fontSize) as? Double == 22)
        #expect(rig.cloud.object(forKey: AppSettings.Key.theme) as? String == "dark")
        #expect(rig.cloud.object(forKey: AppSettings.Key.retentionDays) as? Double == 7)
        // The local copy is written too, so a launch with iCloud unreachable
        // still has the last known settings.
        #expect(rig.local.double(forKey: AppSettings.Key.fontSize) == 22)
        #expect(rig.local.string(forKey: AppSettings.Key.serviceURL(.fiveFilters))
                == "https://rss-ft.fizi.ca")
    }

    @Test("iCloud wins the read when it has the key")
    func cloudValueWinsOnRead() {
        let rig = Rig()
        rig.local.setDouble(14, forKey: AppSettings.Key.fontSize)
        rig.cloud.set(26.0, forKey: AppSettings.Key.fontSize)

        #expect(rig.store.double(forKey: AppSettings.Key.fontSize) == 14)

        rig.store.setCloudEnabled(true)
        #expect(rig.store.double(forKey: AppSettings.Key.fontSize) == 26)
    }

    @Test("Switching the toggle on adopts iCloud's values and publishes the rest")
    func enablingMergesRatherThanClobbers() {
        // Another device is already syncing a dark theme. This one has a font
        // size iCloud hasn't seen. Neither should lose.
        let rig = Rig()
        rig.settings.fontSize = 23
        rig.cloud.set(AppTheme.dark.rawValue, forKey: AppSettings.Key.theme)

        rig.settings.isCloudSyncEnabled = true

        #expect(rig.settings.theme == .dark)
        #expect(rig.settings.fontSize == 23)
        #expect(rig.cloud.object(forKey: AppSettings.Key.fontSize) as? Double == 23)
        // The value iCloud already held is not overwritten on the way up.
        #expect(rig.cloud.object(forKey: AppSettings.Key.theme) as? String == "dark")
    }

    @Test("The toggle's own state stays on the device")
    func toggleIsDeviceLocal() {
        // A device that syncs "sync is on" from another device could never be
        // switched off — and the toggle is a per-device choice anyway.
        let rig = Rig()
        rig.settings.isCloudSyncEnabled = true

        #expect(!rig.cloud.writtenKeys.contains(CloudBackedSettingsStore.enabledKey))
        #expect(rig.local.bool(forKey: CloudBackedSettingsStore.enabledKey) == true)

        let relaunched = CloudBackedSettingsStore(local: rig.local, cloud: rig.cloud)
        #expect(relaunched.isCloudEnabled)
    }

    @Test("Switching the toggle off stops the mirror")
    func disablingStopsWriting() {
        let rig = Rig()
        rig.settings.isCloudSyncEnabled = true
        rig.settings.fontSize = 22

        rig.settings.isCloudSyncEnabled = false
        rig.settings.fontSize = 15

        #expect(rig.cloud.object(forKey: AppSettings.Key.fontSize) as? Double == 22)
        #expect(rig.local.double(forKey: AppSettings.Key.fontSize) == 15)
    }

    // MARK: - Credentials

    @Test("Exercising every setting writes only settings keys to iCloud")
    func onlySettingsKeysAreMirrored() {
        let rig = Rig()
        rig.settings.isCloudSyncEnabled = true

        rig.settings.fontSize = 22
        rig.settings.fontFamily = .serif
        rig.settings.theme = .light
        rig.settings.retentionPolicy = .twoWeeks
        rig.settings.aiSystemPrompt = "Be terse."
        for service in FullTextService.allCases {
            rig.settings.setServiceURL("\(service.rawValue).fizi.ca", for: service)
            rig.settings.setService(service, enabled: true)
        }

        let allowed = Set(AppSettings.Key.synced)
        #expect(Set(rig.cloud.writtenKeys).subtracting(allowed).isEmpty)
        #expect(!rig.cloud.keys.isEmpty)
    }

    @Test("No key the mirror carries is credential-shaped")
    func syncedKeysCarryNoCredentials() {
        // The account is not a settings key at all — it goes to the Keychain
        // through `CredentialStore`, which has no reference to `SettingsStoring`
        // in either direction. This pins the other half: whatever is added to
        // `Key.synced` later, it can't be a credential without failing here.
        let forbidden = ["password", "passwd", "credential", "token", "auth", "secret"]
        for key in AppSettings.Key.synced {
            let lowered = key.lowercased()
            #expect(!forbidden.contains { lowered.contains($0) }, "Suspicious mirrored key: \(key)")
        }
        // 11 scalars — two typography pairs, one per configurable pane, plus the
        // theme, the app icon, retention, reading speed, the progress meter's
        // placement, the AI prompt and the default extractor — and a URL and a
        // toggle for each service. A new key has to be added here deliberately.
        #expect(AppSettings.Key.synced.count == 11 + FullTextService.allCases.count * 2)
    }

    @Test("Saving credentials writes nothing to the key-value store")
    func credentialSaveNeverTouchesTheMirror() throws {
        let rig = Rig()
        rig.settings.isCloudSyncEnabled = true
        let before = rig.cloud.writtenKeys.count

        let keychain = KeychainCredentialStore(
            service: "ca.pickysysadmin.Pondscroll.tests",
            account: UUID().uuidString
        )
        let credentials = GReaderCredentials(
            serverURL: URL(string: "https://rss.fizi.ca")!,
            username: "claude",
            password: "api-password"
        )
        // The test bundle has no keychain entitlement, so the save may refuse —
        // which doesn't weaken the assertion below. Either way the key-value
        // store must be untouched.
        try? keychain.save(credentials)
        defer { try? keychain.clear() }

        #expect(rig.cloud.writtenKeys.count == before)
    }
}
