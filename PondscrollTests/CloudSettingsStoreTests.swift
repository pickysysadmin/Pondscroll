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

        rig.settings.wordsPerMinute = 300
        rig.settings.aiSystemPrompt = "Be terse."

        #expect(rig.cloud.writtenKeys.isEmpty)
        #expect(rig.local.double(forKey: AppSettings.Key.wordsPerMinute) == 300)
    }

    @Test("With the toggle on, a synced setting lands in both stores")
    func enabledWritesToBoth() {
        let rig = Rig()
        rig.settings.isCloudSyncEnabled = true

        rig.settings.wordsPerMinute = 300
        rig.settings.aiSystemPrompt = "Be terse."
        rig.settings.setServiceURL("rss-ft.pickysysadmin.ca", for: .fiveFilters)
        rig.settings.setService(.fiveFilters, enabled: true)
        rig.settings.defaultExtractionSource = .remote(.fiveFilters)

        #expect(rig.cloud.object(forKey: AppSettings.Key.wordsPerMinute) as? Double == 300)
        #expect(rig.cloud.object(forKey: AppSettings.Key.aiSystemPrompt) as? String == "Be terse.")
        #expect(rig.cloud.object(forKey: AppSettings.Key.serviceURL(.fiveFilters)) as? String
                == "https://rss-ft.pickysysadmin.ca")
        #expect(rig.cloud.object(forKey: AppSettings.Key.serviceEnabled(.fiveFilters)) as? Bool == true)
        #expect(rig.cloud.object(forKey: AppSettings.Key.defaultSource) != nil)
        // The local copy is written too, so a launch with iCloud unreachable
        // still has the last known settings.
        #expect(rig.local.double(forKey: AppSettings.Key.wordsPerMinute) == 300)
        #expect(rig.local.string(forKey: AppSettings.Key.serviceURL(.fiveFilters))
                == "https://rss-ft.pickysysadmin.ca")
    }

    @Test("Per-device settings never reach iCloud, even with the toggle on")
    func perDeviceSettingsStayLocal() {
        let rig = Rig()
        rig.settings.isCloudSyncEnabled = true

        rig.settings.fontSize = 22
        rig.settings.fontFamily = .serif
        rig.settings.listFontSize = 14
        rig.settings.listFontFamily = .serif
        rig.settings.theme = .dark
        rig.settings.appIcon = .light
        rig.settings.progressPlacement = .bottom
        rig.settings.retentionPolicy = .oneWeek

        #expect(rig.cloud.writtenKeys.isEmpty)
        #expect(rig.local.double(forKey: AppSettings.Key.fontSize) == 22)
    }

    @Test("A per-device value already in iCloud is ignored")
    func perDeviceReadsIgnoreCloud() {
        // Nothing should put it there, but nothing should honour it either.
        let rig = Rig()
        rig.local.setDouble(14, forKey: AppSettings.Key.fontSize)
        rig.cloud.set(26.0, forKey: AppSettings.Key.fontSize)

        rig.store.setCloudEnabled(true)

        #expect(rig.store.double(forKey: AppSettings.Key.fontSize) == 14)
    }

    // THREAT-MODEL I33
    @Test("The synced list is exactly what issue 63 decided")
    func syncedListIsTheAgreedOne() {
        let expected: Set<String> = [
            AppSettings.Key.wordsPerMinute,
            AppSettings.Key.aiSystemPrompt,
            AppSettings.Key.defaultSource,
            AppSettings.Key.serviceURL(.fiveFilters),
            AppSettings.Key.serviceEnabled(.fiveFilters),
            AppSettings.Key.serviceURL(.mercury),
            AppSettings.Key.serviceEnabled(.mercury),
        ]
        #expect(Set(AppSettings.Key.synced) == expected)
    }

    @Test("iCloud wins the read when it has the key")
    func cloudValueWinsOnRead() {
        let rig = Rig()
        rig.local.setDouble(200, forKey: AppSettings.Key.wordsPerMinute)
        rig.cloud.set(320.0, forKey: AppSettings.Key.wordsPerMinute)

        #expect(rig.store.double(forKey: AppSettings.Key.wordsPerMinute) == 200)

        rig.store.setCloudEnabled(true)
        #expect(rig.store.double(forKey: AppSettings.Key.wordsPerMinute) == 320)
    }

    @Test("Switching the toggle on adopts iCloud's values and publishes the rest")
    func enablingMergesRatherThanClobbers() {
        // Another device is already syncing a reading speed. This one has a
        // prompt iCloud hasn't seen. Neither should lose.
        let rig = Rig()
        rig.settings.aiSystemPrompt = "Be terse."
        rig.settings.wordsPerMinute = 200
        rig.cloud.set(320.0, forKey: AppSettings.Key.wordsPerMinute)

        rig.settings.isCloudSyncEnabled = true

        #expect(rig.settings.wordsPerMinute == 320)
        #expect(rig.settings.aiSystemPrompt == "Be terse.")
        #expect(rig.cloud.object(forKey: AppSettings.Key.aiSystemPrompt) as? String == "Be terse.")
        // The value iCloud already held is not overwritten on the way up.
        #expect(rig.cloud.object(forKey: AppSettings.Key.wordsPerMinute) as? Double == 320)
    }

    @Test("A new device's untouched defaults aren't published")
    func enablingDoesNotPublishDefaults() {
        // iCloud may not have delivered anything yet. Publishing defaults here
        // would overwrite what another device chose once they meet.
        let rig = Rig()

        rig.settings.isCloudSyncEnabled = true

        #expect(rig.cloud.writtenKeys.isEmpty)
    }

    @Test("Clearing a service reaches other devices rather than leaving them the old address")
    func clearingAServicePropagates() {
        let first = Rig()
        first.settings.isCloudSyncEnabled = true
        first.settings.setServiceURL("rss-ft.pickysysadmin.ca", for: .fiveFilters)
        first.settings.setService(.fiveFilters, enabled: true)

        // A second device sharing the same iCloud store has already picked it up.
        let secondLocal = InMemorySettingsStore()
        let secondStore = CloudBackedSettingsStore(local: secondLocal, cloud: first.cloud)
        let second = AppSettings(storage: secondStore, cloud: secondStore)
        second.isCloudSyncEnabled = true
        #expect(second.setting(for: .fiveFilters).isEnabled)

        first.settings.setServiceURL("", for: .fiveFilters)
        second.reloadFromStorage()

        #expect(second.setting(for: .fiveFilters).urlString.isEmpty)
        #expect(!second.setting(for: .fiveFilters).isEnabled)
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
        rig.settings.wordsPerMinute = 300

        rig.settings.isCloudSyncEnabled = false
        rig.settings.wordsPerMinute = 150

        #expect(rig.cloud.object(forKey: AppSettings.Key.wordsPerMinute) as? Double == 300)
        #expect(rig.local.double(forKey: AppSettings.Key.wordsPerMinute) == 150)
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
            rig.settings.setServiceURL("\(service.rawValue).pickysysadmin.ca", for: service)
            rig.settings.setService(service, enabled: true)
        }

        let allowed = Set(AppSettings.Key.synced)
        #expect(Set(rig.cloud.writtenKeys).subtracting(allowed).isEmpty)
        #expect(!rig.cloud.keys.isEmpty)
    }

    // THREAT-MODEL I33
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
        // Reading speed, the AI prompt and the default extractor, and a URL and a
        // toggle for each service. A new key has to be added here deliberately.
        #expect(AppSettings.Key.synced.count == 3 + FullTextService.allCases.count * 2)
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
            serverURL: URL(string: "https://rss.pickysysadmin.ca")!,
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
