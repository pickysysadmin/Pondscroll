//
//  ReaderSettingsTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Chunk 7's settings layer, as far as Chunk 6 built it.
///
/// The persistence is what's under test rather than the numbers themselves:
/// the reader's font has to survive a relaunch, and a relaunch is a second
/// `ReaderSettings` over the same storage.
@Suite("Reader settings")
@MainActor
struct ReaderSettingsTests {

    @Test("Empty storage yields the shipped defaults")
    func defaultsWithNothingStored() {
        let settings = ReaderSettings(storage: InMemorySettingsStore())

        #expect(settings.fontSize == ReaderSettings.defaultFontSize)
        #expect(settings.fontFamily == .system)
        #expect(settings.isDefault)
    }

    @Test("A change survives a relaunch")
    func changesPersist() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)

        settings.fontSize = 21
        settings.fontFamily = .serif

        // A second instance over the same storage is what the next launch sees.
        let relaunched = ReaderSettings(storage: storage)
        #expect(relaunched.fontSize == 21)
        #expect(relaunched.fontFamily == .serif)
        #expect(!relaunched.isDefault)
    }

    @Test("Size steps stop at the ends of the range")
    func sizeStepsClamp() {
        let settings = ReaderSettings(storage: InMemorySettingsStore())

        settings.fontSize = ReaderSettings.fontSizeRange.upperBound
        #expect(!settings.canIncreaseFontSize)
        settings.increaseFontSize()
        #expect(settings.fontSize == ReaderSettings.fontSizeRange.upperBound)

        settings.fontSize = ReaderSettings.fontSizeRange.lowerBound
        #expect(!settings.canDecreaseFontSize)
        settings.decreaseFontSize()
        #expect(settings.fontSize == ReaderSettings.fontSizeRange.lowerBound)
    }

    @Test("An out-of-range size is clamped on the way to storage, not just on screen")
    func outOfRangeSizeIsClampedWhenStored() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)

        settings.fontSize = 400

        #expect(settings.fontSize == ReaderSettings.fontSizeRange.upperBound)
        // The clamped value is what was written — otherwise the next launch
        // reads 400 back and clamps it again forever.
        #expect(ReaderSettings(storage: storage).fontSize == ReaderSettings.fontSizeRange.upperBound)
    }

    @Test("A stored size from outside the range is clamped on read")
    func storedOutOfRangeSizeIsClampedOnRead() {
        // A build with a wider range, or a hand-edited plist.
        let storage = InMemorySettingsStore(
            doubles: ["ca.fizi.Pondscroll.reader.fontSize": 3]
        )
        #expect(ReaderSettings(storage: storage).fontSize == ReaderSettings.fontSizeRange.lowerBound)
    }

    @Test("An unrecognized font family falls back to the system font")
    func unknownFamilyFallsBack() {
        let storage = InMemorySettingsStore(
            strings: ["ca.fizi.Pondscroll.reader.fontFamily": "papyrus"]
        )
        #expect(ReaderSettings(storage: storage).fontFamily == .system)
    }

    @Test("Reset restores the defaults and persists them")
    func resetPersists() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)
        settings.fontSize = 24
        settings.fontFamily = .monospaced

        settings.reset()

        #expect(settings.isDefault)
        let relaunched = ReaderSettings(storage: storage)
        #expect(relaunched.fontSize == ReaderSettings.defaultFontSize)
        #expect(relaunched.fontFamily == .system)
    }

    // MARK: - Appearance

    @Test("Theme defaults to automatic and survives a relaunch")
    func themePersists() {
        let storage = InMemorySettingsStore()
        #expect(ReaderSettings(storage: storage).theme == .automatic)

        let settings = ReaderSettings(storage: storage)
        settings.theme = .dark

        #expect(ReaderSettings(storage: storage).theme == .dark)
    }

    @Test("Resetting typography leaves the theme alone")
    func resetDoesNotTouchTheme() {
        // The reader's popover and the appearance section share `reset()`, and
        // it is a typography reset — the theme picker is a separate control
        // with no reset row of its own.
        let settings = ReaderSettings(storage: InMemorySettingsStore())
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
        #expect(ReaderSettings(storage: storage).retentionDays == CachePruner.defaultRetentionDays)

        let settings = ReaderSettings(storage: storage)
        settings.retentionDays = 7

        #expect(ReaderSettings(storage: storage).retentionDays == 7)
    }

    @Test("Retention is clamped to the pruner's range on write and on read")
    func retentionClamps() {
        // The value round-trips through iCloud key-value storage, where another
        // device's build could have written anything.
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)

        settings.retentionDays = 400
        #expect(settings.retentionDays == CachePruner.retentionRange.upperBound)

        settings.retentionDays = -5
        #expect(settings.retentionDays == CachePruner.retentionRange.lowerBound)

        storage.setDouble(9_000, forKey: ReaderSettings.Key.retentionDays)
        #expect(ReaderSettings(storage: storage).retentionDays == CachePruner.retentionRange.upperBound)
    }

    @Test("Zero is a real retention value, not an unwritten key")
    func zeroRetentionRoundTrips() {
        // The distinction `UserDefaults.double(forKey:)` loses, and the reason
        // `SettingsStoring` returns an optional.
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)
        settings.retentionDays = 0

        #expect(ReaderSettings(storage: storage).retentionDays == 0)
    }

    // MARK: - Supplemental services

    @Test("A bare service host gains https, and http is rejected rather than upgraded")
    func serviceURLFollowsTheTransportRule() {
        let settings = ReaderSettings(storage: InMemorySettingsStore())

        #expect(settings.setServiceURL("rss-ft.fizi.ca", for: .fiveFilters) == nil)
        #expect(settings.setting(for: .fiveFilters).urlString == "https://rss-ft.fizi.ca")

        let rejection = settings.setServiceURL("http://rss-ft.fizi.ca", for: .mercury)
        #expect(rejection != nil)
        #expect(settings.setting(for: .mercury).url == nil)
    }

    @Test("A service URL survives a relaunch; an empty one clears the service")
    func serviceURLPersistsAndClears() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)
        settings.setServiceURL("https://rss-ft.fizi.ca", for: .fiveFilters)
        settings.setService(.fiveFilters, enabled: true)

        let relaunched = ReaderSettings(storage: storage)
        #expect(relaunched.setting(for: .fiveFilters).isEnabled)
        #expect(relaunched.setting(for: .fiveFilters).url?.absoluteString == "https://rss-ft.fizi.ca")

        relaunched.setServiceURL("", for: .fiveFilters)
        #expect(!relaunched.setting(for: .fiveFilters).isEnabled)
        #expect(ReaderSettings(storage: storage).setting(for: .fiveFilters).urlString.isEmpty)
    }

    @Test("A service can't be enabled without a URL to call")
    func serviceNeedsAURL() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)

        settings.setService(.readabilityJS, enabled: true)
        #expect(!settings.setting(for: .readabilityJS).isEnabled)

        // And a stored `true` against an unparsable URL stays off on the way
        // back in, rather than handing Chunk 8 a service it can't call.
        storage.setBool(true, forKey: ReaderSettings.Key.serviceEnabled(.readabilityJS))
        storage.setString("http://nope.example.com", forKey: ReaderSettings.Key.serviceURL(.readabilityJS))
        #expect(!ReaderSettings(storage: storage).setting(for: .readabilityJS).isEnabled)
    }

    // MARK: - AI

    @Test("The AI system prompt persists and resets to the shipped default")
    func aiPromptPersistsAndResets() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)
        #expect(settings.isAISystemPromptDefault)

        settings.aiSystemPrompt = "Answer in limericks."
        #expect(ReaderSettings(storage: storage).aiSystemPrompt == "Answer in limericks.")
        #expect(!ReaderSettings(storage: storage).isAISystemPromptDefault)

        settings.resetAISystemPrompt()
        #expect(ReaderSettings(storage: storage).aiSystemPrompt == ReaderSettings.defaultAISystemPrompt)
    }

    // MARK: - External changes

    @Test("Reloading picks up a value changed underneath it")
    func reloadFromStorageAdoptsExternalChanges() {
        // What an iCloud change from another device looks like: the storage
        // moves, and `didChangeExternallyNotification` asks for a re-read.
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)

        storage.setDouble(21, forKey: ReaderSettings.Key.fontSize)
        storage.setString(AppTheme.dark.rawValue, forKey: ReaderSettings.Key.theme)
        storage.setDouble(3, forKey: ReaderSettings.Key.retentionDays)
        settings.reloadFromStorage()

        #expect(settings.fontSize == 21)
        #expect(settings.theme == .dark)
        #expect(settings.retentionDays == 3)
    }
}
