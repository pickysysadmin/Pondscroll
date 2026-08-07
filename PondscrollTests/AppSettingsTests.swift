//
//  AppSettingsTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// The app-wide settings layer.
///
/// The persistence is what's under test rather than the numbers themselves:
/// the reader's font has to survive a relaunch, and a relaunch is a second
/// `AppSettings` over the same storage.
@Suite("App settings")
@MainActor
struct AppSettingsTests {

    @Test("Empty storage yields the shipped defaults")
    func defaultsWithNothingStored() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        #expect(settings.fontSize == AppSettings.defaultFontSize)
        #expect(settings.fontFamily == .system)
        #expect(settings.isDefault)
    }

    @Test("A change survives a relaunch")
    func changesPersist() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        settings.fontSize = 21
        settings.fontFamily = .serif

        // A second instance over the same storage is what the next launch sees.
        let relaunched = AppSettings(storage: storage)
        #expect(relaunched.fontSize == 21)
        #expect(relaunched.fontFamily == .serif)
        #expect(!relaunched.isDefault)
    }

    @Test("Size steps stop at the ends of the range")
    func sizeStepsClamp() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        settings.fontSize = AppSettings.fontSizeRange.upperBound
        #expect(!settings.canIncreaseFontSize)
        settings.increaseFontSize()
        #expect(settings.fontSize == AppSettings.fontSizeRange.upperBound)

        settings.fontSize = AppSettings.fontSizeRange.lowerBound
        #expect(!settings.canDecreaseFontSize)
        settings.decreaseFontSize()
        #expect(settings.fontSize == AppSettings.fontSizeRange.lowerBound)
    }

    @Test("An out-of-range size is clamped on the way to storage, not just on screen")
    func outOfRangeSizeIsClampedWhenStored() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        settings.fontSize = 400

        #expect(settings.fontSize == AppSettings.fontSizeRange.upperBound)
        // The clamped value is what was written — otherwise the next launch
        // reads 400 back and clamps it again forever.
        #expect(AppSettings(storage: storage).fontSize == AppSettings.fontSizeRange.upperBound)
    }

    @Test("A stored size from outside the range is clamped on read")
    func storedOutOfRangeSizeIsClampedOnRead() {
        // A build with a wider range, or a hand-edited plist.
        let storage = InMemorySettingsStore(
            doubles: ["ca.fizi.Pondscroll.reader.fontSize": 3]
        )
        #expect(AppSettings(storage: storage).fontSize == AppSettings.fontSizeRange.lowerBound)
    }

    @Test("An unrecognized font family falls back to the system font")
    func unknownFamilyFallsBack() {
        let storage = InMemorySettingsStore(
            strings: ["ca.fizi.Pondscroll.reader.fontFamily": "papyrus"]
        )
        #expect(AppSettings(storage: storage).fontFamily == .system)
    }

    @Test("Reset restores the defaults and persists them")
    func resetPersists() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.fontSize = 24
        settings.fontFamily = .monospaced

        settings.reset()

        #expect(settings.isDefault)
        let relaunched = AppSettings(storage: storage)
        #expect(relaunched.fontSize == AppSettings.defaultFontSize)
        #expect(relaunched.fontFamily == .system)
    }

    // MARK: - Appearance

    @Test("Theme defaults to automatic and survives a relaunch")
    func themePersists() {
        let storage = InMemorySettingsStore()
        #expect(AppSettings(storage: storage).theme == .automatic)

        let settings = AppSettings(storage: storage)
        settings.theme = .dark

        #expect(AppSettings(storage: storage).theme == .dark)
    }

    @Test("Resetting typography leaves the theme alone")
    func resetDoesNotTouchTheme() {
        // The reader's popover and the appearance section share `reset()`, and
        // it is a typography reset — the theme picker is a separate control
        // with no reset row of its own.
        let settings = AppSettings(storage: InMemorySettingsStore())
        settings.theme = .light
        settings.fontSize = 24

        settings.reset()

        #expect(settings.theme == .light)
        #expect(settings.isDefault)
    }

    // MARK: - Cache retention

    @Test("Retention defaults to the pruner's default and survives a relaunch")
    func retentionPersists() {
        let storage = InMemorySettingsStore()
        #expect(AppSettings(storage: storage).retentionDays == CachePruner.defaultRetentionDays)

        let settings = AppSettings(storage: storage)
        settings.retentionDays = 7

        #expect(AppSettings(storage: storage).retentionDays == 7)
    }

    @Test("Retention is clamped to the pruner's range on write and on read")
    func retentionClamps() {
        // The value round-trips through iCloud key-value storage, where another
        // device's build could have written anything.
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        settings.retentionDays = 400
        #expect(settings.retentionDays == CachePruner.retentionRange.upperBound)

        settings.retentionDays = -5
        #expect(settings.retentionDays == CachePruner.retentionRange.lowerBound)

        storage.setDouble(9_000, forKey: AppSettings.Key.retentionDays)
        #expect(AppSettings(storage: storage).retentionDays == CachePruner.retentionRange.upperBound)
    }

    @Test("Zero is a real retention value, not an unwritten key")
    func zeroRetentionRoundTrips() {
        // The distinction `UserDefaults.double(forKey:)` loses, and the reason
        // `SettingsStoring` returns an optional.
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.retentionDays = 0

        #expect(AppSettings(storage: storage).retentionDays == 0)
    }

    // MARK: - Supplemental services

    @Test("A bare service host gains https, and http is rejected rather than upgraded")
    func serviceURLFollowsTheTransportRule() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        #expect(settings.setServiceURL("rss-ft.fizi.ca", for: .fiveFilters) == nil)
        #expect(settings.setting(for: .fiveFilters).urlString == "https://rss-ft.fizi.ca")

        let rejection = settings.setServiceURL("http://rss-ft.fizi.ca", for: .mercury)
        #expect(rejection != nil)
        #expect(settings.setting(for: .mercury).url == nil)
    }

    @Test("A service URL survives a relaunch; an empty one clears the service")
    func serviceURLPersistsAndClears() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.setServiceURL("https://rss-ft.fizi.ca", for: .fiveFilters)
        settings.setService(.fiveFilters, enabled: true)

        let relaunched = AppSettings(storage: storage)
        #expect(relaunched.setting(for: .fiveFilters).isEnabled)
        #expect(relaunched.setting(for: .fiveFilters).url?.absoluteString == "https://rss-ft.fizi.ca")

        relaunched.setServiceURL("", for: .fiveFilters)
        #expect(!relaunched.setting(for: .fiveFilters).isEnabled)
        #expect(AppSettings(storage: storage).setting(for: .fiveFilters).urlString.isEmpty)
    }

    @Test("A service can't be enabled without a URL to call")
    func serviceNeedsAURL() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        settings.setService(.mercury, enabled: true)
        #expect(!settings.setting(for: .mercury).isEnabled)

        // And a stored `true` against an unparsable URL stays off on the way
        // back in, rather than handing Chunk 8 a service it can't call.
        storage.setBool(true, forKey: AppSettings.Key.serviceEnabled(.mercury))
        storage.setString("http://nope.example.com", forKey: AppSettings.Key.serviceURL(.mercury))
        #expect(!AppSettings(storage: storage).setting(for: .mercury).isEnabled)
    }

    @Test("The default extractor is on-device until one is chosen, and then persists")
    func defaultSourcePersists() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        #expect(settings.defaultExtractionSource == .local)

        settings.defaultExtractionSource = .remote(.mercury)
        #expect(AppSettings(storage: storage).defaultExtractionSource == .remote(.mercury))
    }

    /// The mirror can hand down a default written by a build that still had the
    /// service — the same reason `Key.legacy` exists.
    @Test("A default naming a service this build doesn't have falls back to on-device")
    func unknownDefaultSourceIsIgnored() {
        let storage = InMemorySettingsStore(
            strings: [AppSettings.Key.defaultSource: "readabilityJS"]
        )
        #expect(AppSettings(storage: storage).defaultExtractionSource == .local)
    }

    /// readability-js was dropped after Chunk 10 — the containerized server
    /// strips the formatting out of what it returns. Its keys have to go with
    /// it: one left in the iCloud mirror outlives every device that wrote it.
    @Test("A removed service's stored keys are cleared on launch")
    func legacyServiceKeysAreCleared() {
        let storage = InMemorySettingsStore(
            strings: ["ca.fizi.Pondscroll.service.readabilityJS.url": "https://readability.example.com"],
            bools: ["ca.fizi.Pondscroll.service.readabilityJS.enabled": true]
        )

        _ = AppSettings(storage: storage)

        for key in AppSettings.Key.legacy {
            #expect(storage.string(forKey: key) == nil)
            #expect(storage.bool(forKey: key) == nil)
        }
    }

    // MARK: - AI

    @Test("The AI system prompt persists and resets to the shipped default")
    func aiPromptPersistsAndResets() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        #expect(settings.isAISystemPromptDefault)

        settings.aiSystemPrompt = "Answer in limericks."
        #expect(AppSettings(storage: storage).aiSystemPrompt == "Answer in limericks.")
        #expect(!AppSettings(storage: storage).isAISystemPromptDefault)

        settings.resetAISystemPrompt()
        #expect(AppSettings(storage: storage).aiSystemPrompt == AppSettings.defaultAISystemPrompt)
    }

    // MARK: - External changes

    @Test("Reloading picks up a value changed underneath it")
    func reloadFromStorageAdoptsExternalChanges() {
        // What an iCloud change from another device looks like: the storage
        // moves, and `didChangeExternallyNotification` asks for a re-read.
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        storage.setDouble(21, forKey: AppSettings.Key.fontSize)
        storage.setString(AppTheme.dark.rawValue, forKey: AppSettings.Key.theme)
        storage.setDouble(3, forKey: AppSettings.Key.retentionDays)
        settings.reloadFromStorage()

        #expect(settings.fontSize == 21)
        #expect(settings.theme == .dark)
        #expect(settings.retentionDays == 3)
    }
}
