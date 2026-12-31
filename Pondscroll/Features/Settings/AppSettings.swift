//
//  AppSettings.swift
//  Pondscroll
//

import SwiftUI

/// Key-value persistence for user settings.
///
/// A protocol rather than `UserDefaults` directly for two reasons. Chunk 7 puts
/// every setting except credentials into `NSUbiquitousKeyValueStore` behind an
/// iCloud toggle; with this seam that is a second conformance and a swap in
/// `AppEnvironment.init`, not an edit to every call site. And a test can hold
/// values in memory instead of writing the real defaults, which a unit-test host
/// shares with whatever else has run.
nonisolated protocol SettingsStoring: Sendable {
    /// Nil when the key has never been written — distinct from a stored zero,
    /// which is why this isn't `UserDefaults`'s own `double(forKey:)`.
    func double(forKey key: String) -> Double?
    func string(forKey key: String) -> String?
    func bool(forKey key: String) -> Bool?
    func setDouble(_ value: Double?, forKey key: String)
    func setString(_ value: String?, forKey key: String)
    func setBool(_ value: Bool?, forKey key: String)
}

/// `@unchecked` because `UserDefaults` isn't marked `Sendable` even though it is
/// documented thread-safe. The alternative — dropping `Sendable` from the
/// protocol — would put the constraint on Chunk 7's iCloud conformance instead,
/// which is the one that genuinely gets touched from a notification callback.
nonisolated struct UserDefaultsSettingsStore: SettingsStoring, @unchecked Sendable {

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func double(forKey key: String) -> Double? {
        defaults.object(forKey: key) as? Double
    }

    func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func bool(forKey key: String) -> Bool? {
        defaults.object(forKey: key) as? Bool
    }

    func setDouble(_ value: Double?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    func setString(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    func setBool(_ value: Bool?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - Appearance

/// The three-way theme picker in Settings.
///
/// Deliberately **not** something the reader reads. `ReaderDocument`'s CSS
/// follows `\.colorScheme` from the SwiftUI environment, so applying this is one
/// `preferredColorScheme` at the root and the web view follows with no
/// reader-side change. It is stored here because it is a persisted user setting
/// and there is exactly one settings object; nothing in
/// `ReaderTypography` or `ReaderDocument` ever sees it.
nonisolated enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Nil means "follow the system", which is what `preferredColorScheme`
    /// wants for the automatic case.
    var colorScheme: ColorScheme? {
        switch self {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Which home-screen icon the app wears.
///
/// The two arts are the same scene at two times of day — dusk with a whisky,
/// dawn with a coffee. `dark` is the one the app ships as its primary icon, so
/// it is both the default here and the case that maps to *no* alternate: iOS
/// spells "use the primary icon" as a nil name, not as a name of its own.
///
/// Stored as an intent rather than read back from the system on demand.
/// `AppIconChanger` is what reconciles the two, and it is the only thing that
/// touches UIKit — this enum stays as testable as `AppTheme`.
/// **Case order is the on-screen order**, and it is Light before Dark to match
/// the theme picker sat directly above it — the two read as one control if their
/// shared words don't line up. It is deliberately not default-first: `dark` is
/// the default and comes second.
nonisolated enum AppIcon: String, CaseIterable, Identifiable, Sendable {
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    /// The asset-catalog name iOS wants, or nil for the primary icon. Must match
    /// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` — a name that isn't in
    /// that list fails the call at runtime rather than at build time.
    var alternateIconName: String? {
        switch self {
        case .dark: nil
        case .light: "AppIconLight"
        }
    }

    /// The inverse, for reading what the system currently has applied. An
    /// unrecognized name — an icon some other build offered — reads as the
    /// primary, which is what such a device would be showing anyway.
    init(alternateIconName: String?) {
        self = AppIcon.allCases.first { $0.alternateIconName == alternateIconName } ?? .dark
    }
}

// MARK: - Reading

/// Where the reader draws how far through the article you are — Issue 31.
///
/// **`disabled` hides the meter and nothing else.** The same fraction is what
/// `ArticleReaderModel.flushScrollProgress` saves as the reading position, so
/// stopping the measurement here would silently take Issue 32's restore with
/// it. This is read in `ArticleReaderView` when deciding what to draw, and
/// nowhere else.
nonisolated enum ReadingProgressPlacement: String, CaseIterable, Identifiable, Sendable {
    case disabled
    case top
    case bottom

    var id: String { rawValue }

    /// Declaration order is picker order, running from no meter to the two
    /// places one can be — not from the shipped position to the new one.
    static let `default` = ReadingProgressPlacement.top

    var displayName: String {
        switch self {
        case .disabled: "Disabled"
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }
}

// MARK: - Supplemental services

/// The remote full-text services Chunk 8 falls back to when local Readability
/// isn't enough. Chunk 7 owns their configuration only — enabled, and a URL.
///
/// A `readabilityJS` case was here through Chunks 7–10 and was removed: the
/// containerized readability-js server strips the formatting out of everything
/// it returns, and the on-device Readability — which is the same library, run
/// against the real page — has no such problem. Two remotes remain for the
/// pages neither of them handles. `Key.legacy` cleans up what it left behind.
nonisolated enum FullTextService: String, CaseIterable, Identifiable, Sendable {
    case fiveFilters
    case mercury

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fiveFilters: "FiveFilters Full-Text RSS"
        case .mercury: "Mercury Parser"
        }
    }

    var placeholder: String {
        switch self {
        case .fiveFilters: "fivefilters.example.com"
        case .mercury: "mercury.example.com"
        }
    }
}

/// One service's configuration. The URL is stored only once it has parsed, so
/// nothing downstream — or in the iCloud mirror — ever holds a half-typed
/// address.
nonisolated struct FullTextServiceSetting: Equatable, Sendable {
    var isEnabled: Bool = false
    var urlString: String = ""

    var url: URL? {
        guard case .success(let url) = ServerAddress.parse(urlString) else { return nil }
        return url
    }

    /// A service with no URL can't be used however the toggle is set.
    var isUsable: Bool { isEnabled && url != nil }
}

// MARK: - Settings

/// Every persisted user setting except the account, which lives in the Keychain.
///
/// Started life in Chunk 6 holding the reader's font size and family, because
/// the reader had to persist them before this screen existed. Chunk 7 grew the
/// same type rather than starting a second one — the appearance section, the
/// retention slider, the service URLs, the AI prompt and the iCloud mirror all
/// need one owner, and view-local `@AppStorage` is neither injectable nor
/// mirrorable.
///
/// It was called `ReaderSettings` through Chunks 6–9, which stopped being true
/// the moment Chunk 7 put the theme, the retention slider and the AI prompt on
/// it. Chunk 10 renamed it, which is the whole of that change — the type, the
/// file and the test suite. `ReaderTypography` keeps its name, because that
/// really is the reader's; `ReaderFontFamily` lost its prefix in Chunk 11, when
/// Pane 2 gained a font setting of its own over the same four cases.
///
/// **`fontSize`/`fontFamily` are Pane 3's, `listFontSize`/`listFontFamily` are
/// Pane 2's.** They are stored under separate keys and neither reads the other;
/// the reader's popover writes the first pair and the article list's the second.
///
/// **Credentials are not here and must never be.** They go to the Keychain via
/// `CredentialStore`, which has no reference to `SettingsStoring` in either
/// direction — the iCloud mirror below writes exactly the keys in `Key.synced`.
@MainActor
@Observable
final class AppSettings {

    nonisolated static let defaultFontSize: Double = 17
    /// Small enough to be dense, large enough to be an accessibility setting in
    /// its own right. Dynamic Type scales the app's chrome; this scales the
    /// article body, which is rendered by WebKit and doesn't see it.
    nonisolated static let fontSizeRange: ClosedRange<Double> = 12...28
    nonisolated static let fontSizeStep: Double = 1

    /// Pane 2's base size, which the text styles it used to be built from put
    /// at body — 17, the same number the reader starts at and a different
    /// setting entirely.
    nonisolated static let defaultListFontSize: Double = 17

    /// What Chunk 9 seeds `LanguageModelSession(instructions:)` with until the
    /// user edits it.
    nonisolated static let defaultAISystemPrompt = """
        Summarize this article in three or four sentences. Stay factual and \
        neutral, keep the author's meaning, and never add information that \
        isn't in the text.
        """

    /// Every key this type writes. Public to the module because the iCloud
    /// merge walks it, and because it is the list a test asserts the ubiquitous
    /// store's contents against — no credential key can appear in it.
    nonisolated enum Key {
        static let fontSize = "ca.pickysysadmin.Pondscroll.reader.fontSize"
        static let fontFamily = "ca.pickysysadmin.Pondscroll.reader.fontFamily"
        static let listFontSize = "ca.pickysysadmin.Pondscroll.list.fontSize"
        static let listFontFamily = "ca.pickysysadmin.Pondscroll.list.fontFamily"
        static let theme = "ca.pickysysadmin.Pondscroll.appearance.theme"
        static let appIcon = "ca.pickysysadmin.Pondscroll.appearance.appIcon"
        static let retentionDays = "ca.pickysysadmin.Pondscroll.cache.retentionDays"
        static let wordsPerMinute = "ca.pickysysadmin.Pondscroll.reading.wordsPerMinute"
        static let progressPlacement = "ca.pickysysadmin.Pondscroll.reading.progressPlacement"
        static let countsImageText = "ca.pickysysadmin.Pondscroll.reading.countsImageText"
        static let aiSystemPrompt = "ca.pickysysadmin.Pondscroll.ai.systemPrompt"
        static let summaryPreference = "ca.pickysysadmin.Pondscroll.ai.summaryPreference"
        static let defaultSource = "ca.pickysysadmin.Pondscroll.service.defaultSource"

        static func serviceURL(_ service: FullTextService) -> String {
            "ca.pickysysadmin.Pondscroll.service.\(service.rawValue).url"
        }

        static func serviceEnabled(_ service: FullTextService) -> String {
            "ca.pickysysadmin.Pondscroll.service.\(service.rawValue).enabled"
        }

        /// Everything the iCloud key-value store carries: what makes a second
        /// device easier to set up and doesn't depend on its screen. Issue #63
        /// has the reasoning. Everything else stays on the device, including
        /// fonts, theme, icon, progress placement, image text and retention.
        ///
        /// The account and API keys are absent by construction. They aren't
        /// settings keys at all, and sync through iCloud Keychain instead.
        static var synced: [String] {
            [wordsPerMinute, aiSystemPrompt, defaultSource]
                + FullTextService.allCases.flatMap { [serviceURL($0), serviceEnabled($0)] }
        }

        /// Keys a removed service left behind on this device. Spelled out rather
        /// than derived, because the case they came from no longer exists.
        static let legacy = [
            "ca.pickysysadmin.Pondscroll.service.readabilityJS.url",
            "ca.pickysysadmin.Pondscroll.service.readabilityJS.enabled",
        ]
    }

    private let storage: any SettingsStoring
    /// Nil when the app was built without an iCloud mirror — the unit tests, and
    /// any future build that drops the capability.
    private let cloud: (any CloudSettingsSyncing)?

    // MARK: Reader typography

    /// Clamped on write, so a value read back from a future build with a wider
    /// range — or a slider bound directly to it — can't produce unreadable body
    /// text. The re-entrant assignment runs `didSet` again and persists the
    /// clamped value, which is the one worth keeping.
    var fontSize: Double = AppSettings.defaultFontSize {
        didSet {
            let clamped = Self.clamp(fontSize)
            guard clamped == fontSize else {
                fontSize = clamped
                return
            }
            storage.setDouble(fontSize, forKey: Key.fontSize)
        }
    }

    var fontFamily: AppFontFamily = .system {
        didSet { storage.setString(fontFamily.rawValue, forKey: Key.fontFamily) }
    }

    /// What the reader hands the web view.
    var typography: ReaderTypography {
        ReaderTypography(fontSize: fontSize, family: fontFamily)
    }

    var canIncreaseFontSize: Bool { fontSize < Self.fontSizeRange.upperBound }
    var canDecreaseFontSize: Bool { fontSize > Self.fontSizeRange.lowerBound }
    /// Reader typography only — it gates the reader popover's reset row, and
    /// theme is not part of what `reset()` puts back.
    var isDefault: Bool {
        fontSize == Self.defaultFontSize && fontFamily == .system
    }

    // MARK: Article list typography

    /// Pane 2's own size and family, stored apart from the reader's on purpose:
    /// a dense list of headlines and a long article are read at different
    /// sizes, and changing one must not move the other. Same range, same step,
    /// same clamping — two settings, one scale.
    var listFontSize: Double = AppSettings.defaultListFontSize {
        didSet {
            let clamped = Self.clamp(listFontSize)
            guard clamped == listFontSize else {
                listFontSize = clamped
                return
            }
            storage.setDouble(listFontSize, forKey: Key.listFontSize)
        }
    }

    var listFontFamily: AppFontFamily = .system {
        didSet { storage.setString(listFontFamily.rawValue, forKey: Key.listFontFamily) }
    }

    /// What Pane 2 builds its fonts from. The Dynamic Type scale is the view's
    /// to fill in — this object has no environment to read it from.
    var listTypography: ListTypography {
        ListTypography(fontSize: listFontSize, family: listFontFamily)
    }

    var canIncreaseListFontSize: Bool { listFontSize < Self.fontSizeRange.upperBound }
    var canDecreaseListFontSize: Bool { listFontSize > Self.fontSizeRange.lowerBound }
    var isListTypographyDefault: Bool {
        listFontSize == Self.defaultListFontSize && listFontFamily == .system
    }

    func increaseListFontSize() {
        listFontSize += Self.fontSizeStep
    }

    func decreaseListFontSize() {
        listFontSize -= Self.fontSizeStep
    }

    func resetListTypography() {
        listFontSize = Self.defaultListFontSize
        listFontFamily = .system
    }

    // MARK: Appearance

    var theme: AppTheme = .automatic {
        didSet { storage.setString(theme.rawValue, forKey: Key.theme) }
    }

    /// Stores the choice; **it does not apply it.** `AppEnvironment.applyAppIcon()`
    /// is what calls UIKit, on the same pattern as the retention slider — this
    /// type has no business importing UIKit, and the setting has to be readable
    /// on macOS, where there is nothing to apply it to.
    var appIcon: AppIcon = .dark {
        didSet { storage.setString(appIcon.rawValue, forKey: Key.appIcon) }
    }

    // MARK: Cache

    /// How long a read article is kept, and equally how far back the sync
    /// backfills read articles — one window, not two. See `RetentionPolicy`.
    ///
    /// Stored as its day count under the same key it has always used, so an
    /// install that predates the picker keeps its value. `always` rides along as
    /// `-1`. Per device, because an iPhone and a Mac have very different room.
    ///
    /// **Changing this deletes nothing on its own.** `AppEnvironment` hands the
    /// new value to `CachePruner`, which applies it at the next prune — the one
    /// at the end of the next sync. See the note on `AppEnvironment.applyRetention`.
    var retentionPolicy: RetentionPolicy = .default {
        didSet {
            storage.setDouble(Double(retentionPolicy.rawValue), forKey: Key.retentionDays)
        }
    }

    // MARK: Reading

    /// The rate the reader's "min read" estimate is calculated at.
    ///
    /// Mirrored through iCloud rather than kept per device: how fast someone
    /// reads is a property of the person, not of the machine they picked the
    /// article up on.
    ///
    /// Stored as a `Double` because `SettingsStoring` has no `Int` — the same
    /// round trip `retentionPolicy` makes.
    ///
    /// **Clamped on the way in, so no out-of-range rate can be held.** The
    /// settings field already refuses to commit one, but this is a `var` any
    /// caller can assign and a value iCloud can deliver, so the invariant is
    /// kept here rather than at the callers. Assigning inside `didSet` does not
    /// re-enter it, so the write below always sees the clamped number.
    var wordsPerMinute: Int = ReadingSpeed.default {
        didSet {
            let clamped = ReadingSpeed.clamped(wordsPerMinute)
            if clamped != wordsPerMinute { wordsPerMinute = clamped }
            storage.setDouble(Double(wordsPerMinute), forKey: Key.wordsPerMinute)
        }
    }

    var isWordsPerMinuteDefault: Bool { wordsPerMinute == ReadingSpeed.default }

    /// Where the reader's progress meter is drawn, or that it isn't. Per device,
    /// because the right place depends on the layout it is drawn in.
    var progressPlacement: ReadingProgressPlacement = .default {
        didSet {
            storage.setString(progressPlacement.rawValue, forKey: Key.progressPlacement)
        }
    }

    /// Whether the reader reads the text in a web comic's images and counts it
    /// toward the word count and read time (#118). On by default.
    ///
    /// Per device rather than mirrored: what it costs — a second download of
    /// each comic image and a Vision pass — is paid by the device doing it, and
    /// a phone on a metered connection may want it off where a Mac doesn't.
    var countsImageText: Bool = true {
        didSet { storage.setBool(countsImageText, forKey: Key.countsImageText) }
    }

    func resetWordsPerMinute() {
        wordsPerMinute = ReadingSpeed.default
    }

    // MARK: Supplemental services

    /// Keyed rather than one property per service, so Chunk 8 can iterate
    /// `FullTextService.allCases` without knowing which ones exist here.
    /// `@Observable` tracks the whole dictionary, which is enough — the settings
    /// screen redraws every row together anyway.
    private(set) var services: [FullTextService: FullTextServiceSetting] = [:]

    func setting(for service: FullTextService) -> FullTextServiceSetting {
        services[service] ?? FullTextServiceSetting()
    }

    /// Which extractor a plain tap on the reader's full-text button runs. The
    /// long-press menu still offers every available source.
    ///
    /// Stored by `ExtractionSource.id`. Whether the chosen service is *usable*
    /// is deliberately not enforced here — a URL can be cleared and typed back
    /// in, and losing the choice in between would be worse than holding it.
    /// `FullTextExtractor.defaultSource` resolves it against what's actually
    /// configured at the moment of the tap.
    var defaultExtractionSource: ExtractionSource = .local {
        didSet { storage.setString(defaultExtractionSource.id, forKey: Key.defaultSource) }
    }

    /// Turning a service on with no valid URL is meaningless, so the toggle is
    /// simply not offered in that state; this still guards it.
    func setService(_ service: FullTextService, enabled: Bool) {
        var setting = self.setting(for: service)
        setting.isEnabled = enabled && setting.url != nil
        services[service] = setting
        storage.setBool(setting.isEnabled, forKey: Key.serviceEnabled(service))
    }

    /// Validates through `ServerAddress`, the same https-only rule the account
    /// uses — a bare host gains `https://`, an explicit `http://` is rejected
    /// rather than upgraded.
    ///
    /// Returns a message to show inline, or nil on success. An empty string
    /// clears the service and switches it off, because a service with no URL
    /// can't be called.
    ///
    /// **Cleared by storing empty values, not by removing the keys.** A read
    /// falls back to the local copy when iCloud has no value, so a removed key
    /// would leave every other device holding the old address.
    @discardableResult
    func setServiceURL(_ input: String, for service: FullTextService) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            services[service] = FullTextServiceSetting()
            storage.setString("", forKey: Key.serviceURL(service))
            storage.setBool(false, forKey: Key.serviceEnabled(service))
            return nil
        }

        switch ServerAddress.parse(trimmed) {
        case .failure(let error):
            return error.localizedDescription
        case .success(let url):
            var setting = self.setting(for: service)
            setting.urlString = url.absoluteString
            services[service] = setting
            storage.setString(setting.urlString, forKey: Key.serviceURL(service))
            return nil
        }
    }

    // MARK: AI

    var aiSystemPrompt: String = AppSettings.defaultAISystemPrompt {
        didSet { storage.setString(aiSystemPrompt, forKey: Key.aiSystemPrompt) }
    }

    var isAISystemPromptDefault: Bool { aiSystemPrompt == Self.defaultAISystemPrompt }

    /// Which model writes summaries (#76). **On-device only until the reader says
    /// otherwise**, because the other choices send the article to Apple.
    ///
    /// Per device and never in `Key.synced`: it's consent to send something off
    /// this device, and turning it on elsewhere isn't consent here.
    var summaryPreference: SummaryPreference = .onDeviceOnly {
        didSet { storage.setString(summaryPreference.rawValue, forKey: Key.summaryPreference) }
    }

    func resetAISystemPrompt() {
        aiSystemPrompt = Self.defaultAISystemPrompt
    }

    // MARK: iCloud

    /// Whether settings mirror through `NSUbiquitousKeyValueStore`.
    ///
    /// Stored on the device, never in the mirror: "does this device sync" is a
    /// per-device choice, and a value that switched itself on from another
    /// device would be unturnoffable.
    ///
    /// Switching it on publishes this device's values for keys iCloud hasn't got
    /// yet, then reads back — so a device that already has settings up there
    /// adopts them rather than clobbering them.
    var isCloudSyncEnabled: Bool = false {
        didSet {
            guard let cloud, cloud.isCloudEnabled != isCloudSyncEnabled else { return }
            cloud.setCloudEnabled(isCloudSyncEnabled)
            if isCloudSyncEnabled {
                publishUnsyncedValues()
                reloadFromStorage()
            }
        }
    }

    /// True when the app has an iCloud mirror to offer at all.
    var isCloudSyncAvailable: Bool { cloud != nil }

    /// Bumped each time values are re-read from storage, so a screen holding a
    /// draft of one, as Settings does, knows to look again.
    private(set) var reloadGeneration = 0

    /// Publishes only what someone actually chose. A new device can turn sync on
    /// before iCloud has delivered anything, so it finds nothing up there, and
    /// seeding its defaults would overwrite the choices another device made.
    private func publishUnsyncedValues() {
        guard let cloud else { return }
        if !cloud.cloudHasValue(forKey: Key.wordsPerMinute), !isWordsPerMinuteDefault {
            storage.setDouble(Double(wordsPerMinute), forKey: Key.wordsPerMinute)
        }
        if !cloud.cloudHasValue(forKey: Key.aiSystemPrompt), !isAISystemPromptDefault {
            storage.setString(aiSystemPrompt, forKey: Key.aiSystemPrompt)
        }
        if !cloud.cloudHasValue(forKey: Key.defaultSource), defaultExtractionSource != .local {
            storage.setString(defaultExtractionSource.id, forKey: Key.defaultSource)
        }
        for service in FullTextService.allCases {
            let setting = self.setting(for: service)
            if !cloud.cloudHasValue(forKey: Key.serviceURL(service)), !setting.urlString.isEmpty {
                storage.setString(setting.urlString, forKey: Key.serviceURL(service))
            }
            if !cloud.cloudHasValue(forKey: Key.serviceEnabled(service)), setting.isEnabled {
                storage.setBool(true, forKey: Key.serviceEnabled(service))
            }
        }
    }

    // MARK: Lifecycle

    init(storage: any SettingsStoring, cloud: (any CloudSettingsSyncing)? = nil) {
        self.storage = storage
        self.cloud = cloud
        self.isCloudSyncEnabled = cloud?.isCloudEnabled ?? false
        // Property observers don't run during `init`, so reading stored values
        // here can't write them straight back out.
        load()
        clearLegacyKeys()
    }

    /// Drops the keys of services this build no longer has. They never reached
    /// iCloud, so only this device needs cleaning.
    ///
    /// Runs on every launch rather than behind a version stamp: it writes only
    /// when a value is actually there, so a device that has already been
    /// cleaned does nothing, and one that syncs a stale value down later still
    /// gets cleaned on the next launch.
    private func clearLegacyKeys() {
        for key in Key.legacy {
            if storage.string(forKey: key) != nil { storage.setString(nil, forKey: key) }
            if storage.bool(forKey: key) != nil { storage.setBool(nil, forKey: key) }
        }
    }

    /// Re-reads everything from storage without writing anything back.
    ///
    /// Called when iCloud hands over a change made on another device. Each
    /// assignment runs its `didSet` and so writes the value straight back to
    /// storage — harmless, since the value written is the one just read, and it
    /// is what keeps the local copy current for the next launch when iCloud is
    /// unreachable.
    func reloadFromStorage() {
        load()
        reloadGeneration += 1
    }

    private func load() {
        if let stored = storage.double(forKey: Key.fontSize) {
            fontSize = Self.clamp(stored)
        }
        if let raw = storage.string(forKey: Key.fontFamily),
           let family = AppFontFamily(rawValue: raw) {
            fontFamily = family
        }
        if let stored = storage.double(forKey: Key.listFontSize) {
            listFontSize = Self.clamp(stored)
        }
        if let raw = storage.string(forKey: Key.listFontFamily),
           let family = AppFontFamily(rawValue: raw) {
            listFontFamily = family
        }
        if let raw = storage.string(forKey: Key.theme),
           let stored = AppTheme(rawValue: raw) {
            theme = stored
        }
        if let raw = storage.string(forKey: Key.appIcon),
           let stored = AppIcon(rawValue: raw) {
            appIcon = stored
        }
        // `nearest`, not `init(rawValue:)`: this key held a free 0–30 slider
        // before the picker existed, so an existing install can carry a number no
        // case names. Snapping to the closest one keeps 12 at 2 weeks instead of
        // silently widening it to the default month.
        if let stored = storage.double(forKey: Key.retentionDays).flatMap(Self.wholeNumber) {
            retentionPolicy = .nearest(toDays: stored)
        }
        // Clamped, not snapped to a preset: this key held one of nine fixed
        // rates before the field existed, and every one of them is inside the
        // range the field accepts — so an existing install, and a device still
        // mirroring in one of those numbers, both land on their own value
        // unchanged.
        if let stored = storage.double(forKey: Key.wordsPerMinute).flatMap(Self.wholeNumber) {
            wordsPerMinute = ReadingSpeed.clamped(stored)
        }
        // A raw value no case names — a placement some later build offered,
        // arriving through the mirror — leaves the default where it is, the same
        // way an unknown theme or app icon does.
        if let raw = storage.string(forKey: Key.progressPlacement),
           let stored = ReadingProgressPlacement(rawValue: raw) {
            progressPlacement = stored
        }
        if let stored = storage.bool(forKey: Key.countsImageText) {
            countsImageText = stored
        }
        if let stored = storage.string(forKey: Key.aiSystemPrompt) {
            aiSystemPrompt = stored
        }
        // An unknown value leaves the default, which keeps articles here.
        if let raw = storage.string(forKey: Key.summaryPreference),
           let stored = SummaryPreference(rawValue: raw) {
            summaryPreference = stored
        }
        // An unrecognized id — a service this build dropped — leaves the
        // default where it is rather than clearing it.
        if let raw = storage.string(forKey: Key.defaultSource),
           let source = ExtractionSource(id: raw) {
            defaultExtractionSource = source
        }
        for service in FullTextService.allCases {
            var setting = FullTextServiceSetting()
            if let url = storage.string(forKey: Key.serviceURL(service)) {
                setting.urlString = url
            }
            // A stored `true` against a URL that no longer parses stays off —
            // the same guard `setService` applies.
            setting.isEnabled = (storage.bool(forKey: Key.serviceEnabled(service)) ?? false)
                && setting.url != nil
            services[service] = setting
        }
    }

    func increaseFontSize() {
        fontSize += Self.fontSizeStep
    }

    func decreaseFontSize() {
        fontSize -= Self.fontSizeStep
    }

    /// Back to the shipped reader typography. The reader's popover is the only
    /// caller — Pane 2 has `resetListTypography()`, and theme, retention,
    /// services and the AI prompt are not part of either.
    func reset() {
        fontSize = Self.defaultFontSize
        fontFamily = .system
    }

    /// A stored number as an `Int`, which traps on NaN and on anything out of
    /// range (#135). These are read at launch, and one of them can come from
    /// iCloud, so a bad value would crash the app every time it opened.
    ///
    /// Nil for one no version ever wrote, and the setting keeps its default. A
    /// guess would be worse: retention reads a low number as "delete".
    nonisolated static func wholeNumber(_ stored: Double) -> Int? {
        // False for NaN as well.
        guard abs(stored) <= 1_000_000 else { return nil }
        // network-rule: well inside `Int`'s range, from the line above.
        return Int(stored.rounded())
    }

    nonisolated static func clamp(_ size: Double) -> Double {
        // NaN passes straight through `min` and `max`.
        guard !size.isNaN else { return defaultFontSize }
        return min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }
}
