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

    @Test("Counting words in images is on by default, kept per device, and survives a relaunch")
    func countsImageTextPersists() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        #expect(settings.countsImageText)
        // The cost is the device's own, so the setting is too (#118).
        #expect(!AppSettings.Key.synced.contains(AppSettings.Key.countsImageText))

        settings.countsImageText = false

        #expect(!AppSettings(storage: storage).countsImageText)
    }

    // THREAT-MODEL I12
    @Test("Summaries stay on the device by default, and the choice is per device (#76)")
    func summaryPreferencePersists() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        #expect(settings.summaryPreference == .onDeviceOnly)
        #expect(!settings.summaryPreference.allowsCloud)
        // Consent on one device isn't consent on another.
        #expect(!AppSettings.Key.synced.contains(AppSettings.Key.summaryPreference))

        settings.summaryPreference = .cloudFirst
        #expect(AppSettings(storage: storage).summaryPreference == .cloudFirst)

        // A value this build doesn't know mustn't be read as consent.
        storage.setString("somethingNew", forKey: AppSettings.Key.summaryPreference)
        #expect(AppSettings(storage: storage).summaryPreference == .onDeviceOnly)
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
            doubles: ["ca.pickysysadmin.Pondscroll.reader.fontSize": 3]
        )
        #expect(AppSettings(storage: storage).fontSize == AppSettings.fontSizeRange.lowerBound)
    }

    @Test("An unrecognized font family falls back to the system font")
    func unknownFamilyFallsBack() {
        let storage = InMemorySettingsStore(
            strings: ["ca.pickysysadmin.Pondscroll.reader.fontFamily": "papyrus"]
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

    // MARK: - Article list typography

    @Test("Pane 2 starts at its own defaults")
    func listDefaultsWithNothingStored() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        #expect(settings.listFontSize == AppSettings.defaultListFontSize)
        #expect(settings.listFontFamily == .system)
        #expect(settings.isListTypographyDefault)
        #expect(settings.listTypography == ListTypography.default)
    }

    @Test("Pane 2's typography survives a relaunch")
    func listTypographyPersists() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        settings.listFontSize = 22
        settings.listFontFamily = .rounded

        let relaunched = AppSettings(storage: storage)
        #expect(relaunched.listFontSize == 22)
        #expect(relaunched.listFontFamily == .rounded)
        #expect(!relaunched.isListTypographyDefault)
    }

    /// The whole point of the second pair of settings: the panes don't move
    /// together.
    @Test("Pane 2's typography and the reader's are independent")
    func listTypographyIsIndependentOfTheReader() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        settings.listFontSize = 13
        settings.listFontFamily = .monospaced

        #expect(settings.fontSize == AppSettings.defaultFontSize)
        #expect(settings.fontFamily == .system)
        #expect(settings.isDefault)

        settings.fontSize = 26
        settings.fontFamily = .serif

        #expect(settings.listFontSize == 13)
        #expect(settings.listFontFamily == .monospaced)

        // And each reset leaves the other pane where it was.
        settings.reset()
        #expect(settings.listFontSize == 13)
        settings.listFontSize = 13
        settings.resetListTypography()
        #expect(settings.isListTypographyDefault)
        #expect(settings.isDefault)
    }

    @Test("Pane 2's size steps stop at the ends of the range")
    func listSizeStepsClamp() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        settings.listFontSize = AppSettings.fontSizeRange.upperBound
        #expect(!settings.canIncreaseListFontSize)
        settings.increaseListFontSize()
        #expect(settings.listFontSize == AppSettings.fontSizeRange.upperBound)

        settings.listFontSize = AppSettings.fontSizeRange.lowerBound
        #expect(!settings.canDecreaseListFontSize)
        settings.decreaseListFontSize()
        #expect(settings.listFontSize == AppSettings.fontSizeRange.lowerBound)
    }

    @Test("A stored Pane 2 size from outside the range is clamped on read")
    func storedOutOfRangeListSizeIsClampedOnRead() {
        let storage = InMemorySettingsStore(
            doubles: ["ca.pickysysadmin.Pondscroll.list.fontSize": 900]
        )
        #expect(AppSettings(storage: storage).listFontSize == AppSettings.fontSizeRange.upperBound)
    }

    @Test("An unrecognized Pane 2 font family falls back to the system font")
    func unknownListFamilyFallsBack() {
        let storage = InMemorySettingsStore(
            strings: ["ca.pickysysadmin.Pondscroll.list.fontFamily": "papyrus"]
        )
        #expect(AppSettings(storage: storage).listFontFamily == .system)
    }

    @Test("Resetting Pane 2 restores the defaults and persists them")
    func listResetPersists() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.listFontSize = 24
        settings.listFontFamily = .serif

        settings.resetListTypography()

        let relaunched = AppSettings(storage: storage)
        #expect(relaunched.listFontSize == AppSettings.defaultListFontSize)
        #expect(relaunched.listFontFamily == .system)
        #expect(relaunched.isListTypographyDefault)
    }

    @Test("Pane 2's keys stay on the device, because they depend on the screen")
    func listKeysStayLocal() {
        #expect(!AppSettings.Key.synced.contains(AppSettings.Key.listFontSize))
        #expect(!AppSettings.Key.synced.contains(AppSettings.Key.listFontFamily))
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
        // `reset()` is the reader popover's, and it is a typography reset — the
        // theme picker is a separate control with no reset row of its own.
        let settings = AppSettings(storage: InMemorySettingsStore())
        settings.theme = .light
        settings.fontSize = 24

        settings.reset()

        #expect(settings.theme == .light)
        #expect(settings.isDefault)
    }

    @Test("The app icon defaults to dark and survives a relaunch")
    func appIconPersists() {
        let storage = InMemorySettingsStore()
        // Issue 19 names the default explicitly: the dusk art the app ships as
        // its primary icon.
        #expect(AppSettings(storage: storage).appIcon == .dark)

        let settings = AppSettings(storage: storage)
        settings.appIcon = .light

        #expect(AppSettings(storage: storage).appIcon == .light)
    }

    @Test("An icon this build no longer offers falls back to the default")
    func unrecognizedAppIconFallsBack() {
        // iCloud can hand down a name from a build that offered a third icon.
        let storage = InMemorySettingsStore(
            strings: ["ca.pickysysadmin.Pondscroll.appearance.appIcon": "midnight"]
        )
        #expect(AppSettings(storage: storage).appIcon == .dark)
    }

    @Test("The default icon is the primary, not an alternate")
    func darkIconMapsToNoAlternate() {
        // UIKit spells "the shipped icon" as a nil name. Handing it the string
        // "dark" instead would fail the call at runtime, since no such entry is
        // in `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`.
        #expect(AppIcon.dark.alternateIconName == nil)
        #expect(AppIcon.light.alternateIconName == "AppIconLight")
    }

    @Test("Reading the system's icon name round-trips every case")
    func appIconRoundTripsThroughItsAlternateName() {
        // What `AppIconChanger.current` does to decide whether a swap is even
        // needed — an icon that didn't survive this would re-apply on every
        // launch, and each re-apply is another system alert.
        for icon in AppIcon.allCases {
            #expect(AppIcon(alternateIconName: icon.alternateIconName) == icon)
        }
        #expect(AppIcon(alternateIconName: "AppIconRetired") == .dark)
    }

    @Test("The icon picker reads in the same order as the theme picker")
    func appIconCasesRunLightToDark() {
        // The two segmented pickers sit one above the other and share the words
        // "Light" and "Dark". `allCases` is what orders the segments, so this is
        // the only thing holding them in the same order — and reordering an enum
        // is the kind of edit that looks free.
        #expect(AppIcon.allCases == [.light, .dark])
        #expect(Array(AppTheme.allCases.map(\.displayName).suffix(2)) == ["Light", "Dark"])
        // Second, not first: the default is dark, and the order is about the
        // picker above it rather than about which case ships.
        #expect(AppSettings(storage: InMemorySettingsStore()).appIcon == .dark)
    }

    @Test("The app icon choice stays on the device")
    func appIconKeyStaysLocal() {
        #expect(!AppSettings.Key.synced.contains(AppSettings.Key.appIcon))
    }

    #if os(iOS)
    @Test("The build ships the alternate icon the picker offers")
    func alternateIconReachedTheBundle() {
        // `supportsAlternateIcons` is false unless the catalog's alternates made
        // it into `CFBundleAlternateIcons`, which is a build setting away from
        // being true — `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`. Nothing
        // else in the suite would notice that setting being dropped: the enum,
        // the storage and the picker all keep working, and only the tap does
        // nothing. Settings hides the row when this is false, so the regression
        // is a missing control rather than an error.
        #expect(AppIconChanger.isSupported)
    }
    #endif

    // MARK: - Cache retention

    @Test("Retention defaults to a month and survives a relaunch")
    func retentionPersists() {
        let storage = InMemorySettingsStore()
        #expect(AppSettings(storage: storage).retentionPolicy == .default)

        let settings = AppSettings(storage: storage)
        settings.retentionPolicy = .oneWeek

        #expect(AppSettings(storage: storage).retentionPolicy == .oneWeek)
    }

    @Test("Always survives the round trip through a Double")
    func alwaysRoundTrips() {
        // `always` is stored as -1, which is the reason it is -1 and not
        // `Int.max`: the key is a `Double` and always has been.
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.retentionPolicy = .always

        #expect(storage.double(forKey: AppSettings.Key.retentionDays) == -1)
        #expect(AppSettings(storage: storage).retentionPolicy == .always)
    }

    @Test("A stored value no case names is read as the nearest one")
    func storedRetentionSnapsToNearestCase() {
        // Two ways to arrive here: an install that predates the picker, whose
        // key holds a free 0–30 slider value, and another device's build writing
        // anything at all through iCloud key-value storage.
        let storage = InMemorySettingsStore()

        storage.setDouble(12, forKey: AppSettings.Key.retentionDays)
        #expect(AppSettings(storage: storage).retentionPolicy == .twoWeeks)

        storage.setDouble(9_000, forKey: AppSettings.Key.retentionDays)
        #expect(AppSettings(storage: storage).retentionPolicy == .oneMonth)

        storage.setDouble(-5, forKey: AppSettings.Key.retentionDays)
        #expect(AppSettings(storage: storage).retentionPolicy == .never)
    }

    @Test("Never is a real retention value, not an unwritten key")
    func neverRetentionRoundTrips() {
        // The distinction `UserDefaults.double(forKey:)` loses, and the reason
        // `SettingsStoring` returns an optional. `never` stores as 0, so it is
        // the case that would come back as the default if the optional were lost.
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.retentionPolicy = .never

        #expect(AppSettings(storage: storage).retentionPolicy == .never)
    }

    // MARK: - Reading

    @Test("Words per minute defaults to 250 and survives a relaunch")
    func wordsPerMinutePersists() {
        let storage = InMemorySettingsStore()
        #expect(AppSettings(storage: storage).wordsPerMinute == 250)
        #expect(ReadingSpeed.default == 250)

        let settings = AppSettings(storage: storage)
        settings.wordsPerMinute = 337

        #expect(storage.double(forKey: AppSettings.Key.wordsPerMinute) == 337)
        #expect(AppSettings(storage: storage).wordsPerMinute == 337)
    }

    @Test("An arbitrary rate is kept as typed, not snapped to a preset")
    func wordsPerMinuteKeepsArbitraryRates() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        settings.wordsPerMinute = 260

        #expect(settings.wordsPerMinute == 260)
    }

    @Test("An out-of-range rate is clamped rather than held")
    func wordsPerMinuteClampsOnAssignment() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        settings.wordsPerMinute = 9_000
        #expect(settings.wordsPerMinute == 999)

        settings.wordsPerMinute = 0
        #expect(settings.wordsPerMinute == 1)

        settings.wordsPerMinute = -20
        #expect(settings.wordsPerMinute == 1)
    }

    @Test("A clamped rate is what gets written, so the mirror never carries the raw one")
    func wordsPerMinuteStoresTheClampedRate() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)

        settings.wordsPerMinute = 9_000

        #expect(storage.double(forKey: AppSettings.Key.wordsPerMinute) == 999)
    }

    @Test("An out-of-range stored rate is clamped on load")
    func storedReadingSpeedIsClampedOnLoad() {
        // Nothing local writes a value like this; the mirror can, from a build
        // whose range is not this one.
        let storage = InMemorySettingsStore()
        storage.setDouble(4_000, forKey: AppSettings.Key.wordsPerMinute)

        #expect(AppSettings(storage: storage).wordsPerMinute == 999)
    }

    @Test("Every rate the old preset picker could store still loads unchanged")
    func storedPresetRatesSurviveTheMigration() {
        // The nine values the picker wrote before the field replaced it. All of
        // them are inside the range, so nobody's choice moves.
        for preset in [100, 150, 200, 250, 300, 350, 400, 450, 500] {
            let storage = InMemorySettingsStore()
            storage.setDouble(Double(preset), forKey: AppSettings.Key.wordsPerMinute)

            #expect(AppSettings(storage: storage).wordsPerMinute == preset)
        }
    }

    @Test("Reset puts the rate back to 250")
    func resetWordsPerMinuteRestoresTheDefault() {
        let settings = AppSettings(storage: InMemorySettingsStore())
        settings.wordsPerMinute = 400
        #expect(!settings.isWordsPerMinuteDefault)

        settings.resetWordsPerMinute()

        #expect(settings.wordsPerMinute == 250)
        #expect(settings.isWordsPerMinuteDefault)
    }

    @Test("Reading speed follows the person, so it is mirrored")
    func wordsPerMinuteIsSynced() {
        #expect(AppSettings.Key.synced.contains(AppSettings.Key.wordsPerMinute))
    }

    // MARK: - Progress meter placement

    @Test("A fresh install puts the progress meter at the top")
    func progressPlacementDefaultsToTop() {
        #expect(AppSettings(storage: InMemorySettingsStore()).progressPlacement == .top)
        #expect(ReadingProgressPlacement.default == .top)
    }

    @Test("A chosen placement survives a relaunch")
    func progressPlacementPersists() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.progressPlacement = .bottom

        #expect(AppSettings(storage: storage).progressPlacement == .bottom)
    }

    @Test("A placement this build doesn't know leaves the default alone")
    func unknownProgressPlacementFallsBackToTheDefault() {
        // What a later build's extra case would look like arriving through the
        // iCloud mirror. The same shape the theme and app-icon keys have.
        let storage = InMemorySettingsStore()
        storage.setString("floating", forKey: AppSettings.Key.progressPlacement)

        #expect(AppSettings(storage: storage).progressPlacement == .top)
    }

    @Test("Where the meter goes depends on the layout, so it stays on the device")
    func progressPlacementStaysLocal() {
        #expect(!AppSettings.Key.synced.contains(AppSettings.Key.progressPlacement))
    }

    // MARK: - Supplemental services

    @Test("A bare service host gains https, and http is rejected rather than upgraded")
    func serviceURLFollowsTheTransportRule() {
        let settings = AppSettings(storage: InMemorySettingsStore())

        #expect(settings.setServiceURL("rss-ft.pickysysadmin.ca", for: .fiveFilters) == nil)
        #expect(settings.setting(for: .fiveFilters).urlString == "https://rss-ft.pickysysadmin.ca")

        let rejection = settings.setServiceURL("http://rss-ft.pickysysadmin.ca", for: .mercury)
        #expect(rejection != nil)
        #expect(settings.setting(for: .mercury).url == nil)
    }

    @Test("A service URL survives a relaunch; an empty one clears the service")
    func serviceURLPersistsAndClears() {
        let storage = InMemorySettingsStore()
        let settings = AppSettings(storage: storage)
        settings.setServiceURL("https://rss-ft.pickysysadmin.ca", for: .fiveFilters)
        settings.setService(.fiveFilters, enabled: true)

        let relaunched = AppSettings(storage: storage)
        #expect(relaunched.setting(for: .fiveFilters).isEnabled)
        #expect(relaunched.setting(for: .fiveFilters).url?.absoluteString == "https://rss-ft.pickysysadmin.ca")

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
            strings: ["ca.pickysysadmin.Pondscroll.service.readabilityJS.url": "https://readability.example.com"],
            bools: ["ca.pickysysadmin.Pondscroll.service.readabilityJS.enabled": true]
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
        #expect(settings.retentionPolicy == .threeDays)
    }
}
