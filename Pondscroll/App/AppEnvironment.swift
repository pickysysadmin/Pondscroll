//
//  AppEnvironment.swift
//  Pondscroll
//

import Foundation
import SwiftData

/// What the chrome says about the last sync.
///
/// A value rather than a set of booleans on the environment, because the three
/// interesting outcomes are mutually exclusive and the sidebar renders exactly
/// one of them.
nonisolated enum SyncState: Equatable {
    case idle
    case syncing
    /// The pull failed outright. `sync()` threw, so the cache is unchanged from
    /// wherever the failure happened.
    case failed(String)
    /// The pull succeeded but something needs saying — a queued change the
    /// server refused, or a unread list that hit the ceiling. Non-blocking by
    /// design: offline is the normal state for a reader.
    case warning(String)
    /// The pull succeeded and did something big but correct, and the user is
    /// told so they can tell a large legitimate sync from a large wrong one.
    /// Ranks below every `warning`: nothing here is a problem, and a real
    /// problem must not be pushed off the one banner line by a notice.
    case notice(String)

    var isSyncing: Bool { self == .syncing }

    var message: String? {
        switch self {
        case .idle, .syncing: nil
        case .failed(let text), .warning(let text), .notice(let text): text
        }
    }

    /// Reads a completed report. The pull already succeeded by the time this is
    /// called — a thrown `sync()` never gets here.
    static func afterSuccessfulPull(_ report: SyncReport) -> SyncState {
        if let failure = report.pushFailure {
            return .unsentChanges(report.pendingOperations, failure)
        }
        // Truncation outranks a discarded id, because it is the one that says
        // the list the app acted on was incomplete. Testing the discard first
        // meant a single unreadable id — one, in a stream of 25,000 — showed its
        // own warning on every sync forever and the truncation notice never
        // appeared at all, including where both were true and truncation was the
        // actionable one. Where a discard is *why* the pull stopped, both facts
        // go in the one sentence rather than one replacing the other.
        let discarded = report.discardedIDs
        let noun = discarded == 1 ? "article id" : "article ids"
        if report.isTruncated {
            if discarded > 0 {
                return .warning(
                    "Pondscroll couldn't read \(discarded) \(noun) your server sent, "
                        + "and stopped checking early."
                )
            }
            return .warning(
                "Only the newest \(GReaderClient.maxUnreadIDs) unread articles were checked."
            )
        }
        if discarded > 0 {
            return .warning("Your server sent \(discarded) \(noun) Pondscroll couldn't read.")
        }
        // Read-by-absence, reported rather than asked about. `reconcile` marks
        // read whatever the server's unread list left out, which on a server
        // that read a lot elsewhere is the same bulk transition the mark-all
        // button guards with a destructive-role dialog — but a sync is
        // reporting what already happened on another device, not taking an
        // action, so it does not ask. What it owes the user is visibility: a
        // sync that marks 400 read must not look like one that marks none.
        if report.markedRead >= markedReadNoticeThreshold {
            return .notice("\(report.markedRead) articles were marked read on another device.")
        }
        return .idle
    }

    /// The one sentence an unsent queue gets, wherever the push that failed
    /// happened to run. A sync reports it through `afterSuccessfulPull`; a
    /// background push has no pull to report and calls this directly.
    static func unsentChanges(_ count: Int, _ failure: String) -> SyncState {
        let noun = count == 1 ? "change" : "changes"
        return .warning("\(count) \(noun) still to send — \(failure)")
    }

    /// Where read-by-absence stops being routine. Below this it is the ordinary
    /// trickle of reading a few articles on a phone, and a banner on every sync
    /// would train the user to ignore the banner — which is the one that also
    /// carries push failures and truncation. Above it, the count is worth a
    /// line of secondary text.
    static let markedReadNoticeThreshold = 20
}

/// How far a Clear Cache has got.
///
/// Split into stages rather than a bare `isBusy` because the stages differ in
/// what they have already destroyed. `pushing` has deleted nothing and can be
/// abandoned safely; `resyncing` runs against an already-empty store and is
/// only a refresh. Those two facts are what the failure messages below have to
/// tell apart, and what decides whether another writer is allowed near the
/// store — see `isPurging`.
nonisolated enum CacheClearState: Equatable {
    case idle
    /// Sending queued read/unread changes to the server. Nothing is deleted at
    /// this stage, and nothing will be if it fails.
    case pushing
    /// Emptying the store.
    case clearing
    /// The cache is gone; the rebuild from the server is running.
    case resyncing
    case failed(String)
    case finished

    /// The window in which the store must have exactly one writer: the queue
    /// drain and the delete. The rebuild afterwards is an ordinary refresh and
    /// is deliberately *not* covered — the clear drives that refresh itself,
    /// and blocking it here would deadlock the last stage against its own
    /// guard.
    var isPurging: Bool { self == .pushing || self == .clearing }

    /// The whole run, rebuild included. What the button disables on.
    var isRunning: Bool { isPurging || self == .resyncing }

    var message: String? {
        switch self {
        case .idle: nil
        case .pushing: "Sending unsent changes…"
        case .clearing: "Clearing the cache…"
        case .resyncing: "Downloading everything again…"
        case .failed(let text): text
        case .finished: "Cache cleared and rebuilt from the server."
        }
    }
}

/// Everything the app builds once at launch and hands down the view tree.
///
/// This is where Chunks 1–3 finally get wired together: one `ModelContainer`,
/// one `SwiftDataStore` over it, and the `SyncEngine`, `PendingOperationQueue`
/// and `CachePruner` all hanging off that same store — it conforms to
/// `ArticleStore`, `FeedStore` and `PendingOperationStore`, so there is exactly
/// one context writing to the cache.
@MainActor
@Observable
final class AppEnvironment {

    /// Passed by the UI test runner. Swaps in an in-memory container and
    /// suppresses the automatic launch sync, so a test run can't touch the real
    /// cache or the dev account.
    static let uiTestingArgument = "-PondscrollUITesting"

    private static let lastSyncDefaultsKey = "ca.pickysysadmin.Pondscroll.lastSyncedAt"

    /// Which account the cache on disk belongs to, as `serverURL|username`.
    ///
    /// **Not a credential** — no password, nothing secret, which is why it can
    /// live in defaults rather than the Keychain. It exists because the schema
    /// cannot tell one account's `feed/2` from another's, so without it the only
    /// safe answer to "is this the account the cache belongs to?" with no
    /// credential in hand is *no*, and a Keychain read that fails once — a
    /// locked device on the first unlock after a reboot — costs the whole cache
    /// on the next sign-in. With it, that question has an answer.
    private static let cacheOwnerDefaultsKey = "ca.pickysysadmin.Pondscroll.cacheOwner"

    /// True when this process is the unit-test host rather than the app. The
    /// UI-test *target* runs out of process and is covered by the launch
    /// argument instead — the runner injects XCTest into itself, not into
    /// Pondscroll.
    private static var isHostingTests: Bool {
        NSClassFromString("XCTestCase") != nil
    }

    let container: ModelContainer
    let store: SwiftDataStore
    let queue: PendingOperationQueue
    let pruner: CachePruner
    let favicons: FaviconLoader
    let sidebar: SidebarModel
    let articleList: ArticleListModel
    let reader: ArticleReaderModel
    /// Pane 3's Apple Intelligence summary. Shadows the reader — same one
    /// instance, pointed at whichever article the reader is showing.
    let summary: ArticleSummaryModel
    /// Whether Settings offers Private Cloud Compute (#76). It needs the same
    /// hardware as the on-device model, so that one is asked: asking Private
    /// Cloud Compute itself would contact Apple before the reader chose to.
    let offersPrivateCloud: Bool
    /// The one owner of every persisted setting except the account. Chunk 6
    /// built it for the reader's font; Chunk 7 grew it into the whole Settings
    /// screen and put the iCloud mirror underneath it.
    let settings: AppSettings
    /// Full-text extraction, and the Readability library behind it. Settings
    /// reads `extraction.library` for the version row; the reader goes through
    /// `ArticleReaderModel`.
    let extraction: FullTextExtractor
    /// Where the user was when the app last went away: Pane 1's selection,
    /// Pane 2's filter, and the article Pane 3 had open. Read once by
    /// `RootView.task` and by `ArticleListModel.init`; written as those change.
    ///
    /// Local defaults rather than the settings storage, even when the iCloud
    /// mirror is on — see `ReadingSession` for why this one thing isn't a
    /// setting.
    let readingSession: ReadingSessionStore
    /// Supplemental-service API keys. Keychain-backed, and deliberately not
    /// reachable through `settings` — Settings binds to `hasKey(for:)`, which
    /// answers without reading the secret.
    let serviceKeys: any ServiceKeyStoring
    /// Built with the environment rather than with Settings, because the real
    /// store's transaction listener has to be running from launch.
    let tips: any TipStoring

    let isUITesting: Bool
    /// Set when the on-disk container couldn't be opened and an in-memory one
    /// was substituted. Surfaced rather than swallowed — silently running on a
    /// cache that evaporates at quit would look like a sync bug forever.
    let startupFailure: String?

    private let credentialStore: any CredentialStoring
    /// Held so the sync client is built on the same transport as everything
    /// else. A test that gates HTTP has to be able to gate the sync too.
    private let session: URLSession
    private let defaults: UserDefaults
    /// Nil in the test host and under UI testing, where the process must not
    /// touch the developer's real iCloud account.
    private let cloudSettings: (any KeyValueStoring)?
    private var cloudObserver: (any NSObjectProtocol)?
    /// The account in iCloud Keychain. Nil wherever `cloudSettings` is nil,
    /// for the same reason. `credentialStore` stays this device's own copy, so
    /// a device that loses iCloud stays signed in.
    private let cloudCredentialStore: (any CredentialStoring)?
    /// Nil wherever `cloudCredentialStore` is.
    private let mirroredServiceKeys: CloudBackedServiceKeyStore?
    /// Set while an account is being replaced or removed, which suspends more
    /// than once. Reconciling in that window would act on a half-finished change.
    private var isChangingAccount = false

    /// Two different accounts, found on turning sync on. `SettingsView` asks
    /// which to keep, and sync stays off until it is answered.
    private(set) var accountConflict: AccountConflict?
    /// Why sync couldn't be turned on. Shown under the toggle.
    private(set) var cloudSyncError: String?

    private(set) var credentials: GReaderCredentials?
    private(set) var syncEngine: SyncEngine?
    /// The sync currently in flight, if any. Held so that it can be cancelled
    /// *and waited for* — see `stopSync`.
    private var syncTask: Task<Void, Never>?
    private(set) var syncState: SyncState = .idle
    private(set) var lastSyncedAt: Date?
    /// Bumped every time the cache is emptied. `RootView` watches it and pops
    /// the reader: Pane 3 holds an article snapshot rather than reading the
    /// store, so nothing else would tell it that the article is gone.
    private(set) var cacheGeneration = 0

    /// How far the Clear Cache control has got, and what to say about it.
    /// `.idle` between runs; the Settings section renders `message`.
    private(set) var cacheClearState: CacheClearState = .idle

    /// Issue #77: the system is asking apps to hold back optional work, under
    /// thermal or battery pressure. `RootView` feeds it from SwiftUI's
    /// `systemPrefersReducedResourceUsage`.
    ///
    /// Only work nobody asked for is held: the launch sync and the favicon
    /// backfill. A user-initiated refresh, opening an article, full text and
    /// summarize all go ahead, and so does `pushPendingChanges` — that protects
    /// read state rather than being optional.
    ///
    /// Clearing it runs nothing by itself; `catchUpOnDeferredWork()` does, on
    /// the next return to the foreground. See there for why.
    var prefersReducedResourceUsage = false
    /// An automatic refresh arrived while resource usage was reduced. Cleared by
    /// any refresh that actually runs, so a pull-to-refresh in the meantime
    /// means there is nothing left to catch up on.
    private(set) var isRefreshDeferred = false
    /// The launch favicon backfill was skipped for the same reason. A refresh
    /// that runs does the backfill too, so it clears this as well.
    private(set) var isIconBackfillDeferred = false

    /// True until an account exists. The sign-in sheet is modal on this.
    var needsAccount: Bool { credentials == nil }

    /// The FreshRSS host, shown at the top of Pane 1.
    // origin-rule: only shows the server's name in the sidebar.
    var serverHost: String { credentials?.serverURL.host() ?? "No account" }

    /// The two accounts behind `accountConflict`.
    struct AccountConflict: Equatable {
        enum Choice { case thisDevice, iCloud }

        let thisDevice: GReaderCredentials
        let iCloud: GReaderCredentials
    }

    /// Where a UI-test run's settings go.
    ///
    /// Not `.standard`: the runner launches the real app bundle, so a test that
    /// drags the font size or flips the theme would otherwise change — and
    /// leave changed — the developer's own settings, and the next run would
    /// start from wherever the last one stopped. Wiped at launch, so every
    /// seeded run begins at the documented defaults.
    static let uiTestingDefaultsSuite = "ca.pickysysadmin.Pondscroll.uitests"

    /// Suppresses the wipe above for the second half of a persistence test —
    /// change a setting, relaunch with this, confirm it survived. Without it
    /// there would be no way to tell a setting that persisted from one that was
    /// never written, because every launch would start clean.
    static let keepUITestingSettingsArgument = "-PondscrollUITestKeepSettings"

    /// Gives the fake tip store offers. Off by default, so every other UI test
    /// sees the Settings screen a user does before the products go live.
    static let uiTestingTipOffersArgument = "-PondscrollUITestTipOffers"

    /// Lets the launch sign-in sheet come up during a UI test, which it
    /// otherwise never does. The credential store is ephemeral under UI
    /// testing, so this is the fresh-install screen. Issue #110's Quit button
    /// lives there and nothing else would reach it.
    static let uiTestingNeedsAccountArgument = "-PondscrollUITestNeedsAccount"

    /// See `uiTestingNeedsAccountArgument`.
    var showsAccountSheetUnderUITesting: Bool {
        isUITesting && ProcessInfo.processInfo.arguments.contains(Self.uiTestingNeedsAccountArgument)
    }

    init(
        credentialStore: (any CredentialStoring)? = nil,
        defaults: UserDefaults? = nil,
        inMemory: Bool? = nil,
        session: URLSession = .keepingNothing,
        cloudSettings: (any KeyValueStoring)? = nil,
        cloudCredentials: (any CredentialStoring)? = nil,
        cloudServiceKeys: (any ServiceKeyMirroring)? = nil,
        serviceKeys: (any ServiceKeyStoring)? = nil,
        summarizer: (any ArticleSummarizing)? = nil,
        cloudSummarizer: (any ArticleSummarizing)? = nil,
        tips: (any TipStoring)? = nil
    ) {
        let uiTesting = ProcessInfo.processInfo.arguments.contains(Self.uiTestingArgument)
        self.isUITesting = uiTesting
        if let tips {
            self.tips = tips
        } else if uiTesting || Self.isHostingTests {
            let wantsOffers = ProcessInfo.processInfo.arguments.contains(Self.uiTestingTipOffersArgument)
            self.tips = FakeTipStore(offers: wantsOffers ? FakeTipStore.sampleOffers : [])
        } else {
            self.tips = TipStore()
        }
        // The Keychain survives an install and is shared by every launch on the
        // device, so a UI-test run would otherwise read whatever account was
        // last signed in there — and a sign-in during one would leave a real
        // credential behind. Withheld from a test host for the same reason the
        // ubiquitous store is: neither may touch the developer's own state.
        self.credentialStore = credentialStore
            ?? ((uiTesting || Self.isHostingTests)
                ? EphemeralCredentialStore() : KeychainCredentialStore())

        self.session = session

        let resolvedDefaults: UserDefaults
        if let defaults {
            resolvedDefaults = defaults
        } else if uiTesting, let scratch = UserDefaults(suiteName: Self.uiTestingDefaultsSuite) {
            let keep = ProcessInfo.processInfo.arguments
                .contains(Self.keepUITestingSettingsArgument)
            if !keep {
                scratch.removePersistentDomain(forName: Self.uiTestingDefaultsSuite)
            }
            resolvedDefaults = scratch
        } else {
            resolvedDefaults = .standard
        }
        let defaults = resolvedDefaults
        self.defaults = defaults
        // The real ubiquitous store is a process singleton wired to the app's
        // iCloud container. A test host or a UI-test run that wrote it would
        // write the developer's actual iCloud account, so neither gets one and
        // the toggle reports itself unavailable there.
        // `isAvailable` is false on a build without the iCloud entitlement and
        // false with no iCloud account signed in; either way there is nothing
        // to mirror to, and the toggle says so rather than pretending. On an
        // unentitled build it answers without touching the ubiquitous store at
        // all, which is what keeps the KVS daemon quiet at launch.
        self.cloudSettings = cloudSettings
            ?? ((uiTesting || Self.isHostingTests || !UbiquitousKeyValueStore.isAvailable)
                ? nil : UbiquitousKeyValueStore())
        // Only alongside the real store. A test that hands in a fake key-value
        // store must never get the real iCloud Keychain by default: that is the
        // developer's own account.
        let usesRealCloud = self.cloudSettings is UbiquitousKeyValueStore
        self.cloudCredentialStore = cloudCredentials
            ?? (usesRealCloud ? KeychainCredentialStore(scope: .iCloud) : nil)

        // The unit tests run inside this app host, so `@main` runs first and
        // builds an environment nothing asked for. Its container has to be
        // in-memory: the XCTest device container has no Application Support
        // directory and CoreData spends a page of log on failing to create one —
        // and a test host must not be able to write the real cache anyway.
        let wantsMemory = inMemory ?? (uiTesting || Self.isHostingTests)
        var failure: String?
        var built: ModelContainer
        do {
            built = try PondscrollSchema.container(inMemory: wantsMemory)
        } catch {
            // An unopenable store is recoverable in the sense that the app can
            // still run and re-sync; it is not recoverable silently.
            failure = "The article cache couldn't be opened, so nothing will be "
                + "kept after you quit. (\(error.localizedDescription))"
            guard let fallback = try? PondscrollSchema.container(inMemory: true) else {
                fatalError("The Pondscroll schema is invalid: \(error)")
            }
            built = fallback
        }
        self.container = built
        self.startupFailure = failure

        let store = SwiftDataStore(modelContainer: built)
        self.store = store
        let queue = PendingOperationQueue(articles: store, operations: store)
        self.queue = queue
        // Same `defaults` the sync timestamp uses, so a test that passes a
        // scratch suite gets one for the settings too. The iCloud mirror wraps
        // it rather than replacing it: every value is written locally whether
        // or not the toggle is on, so a launch with iCloud unreachable still
        // has the last known settings.
        let local = UserDefaultsSettingsStore(defaults: defaults)
        let settingsStorage: any SettingsStoring
        let cloudControl: (any CloudSettingsSyncing)?
        if let cloudSettings = self.cloudSettings {
            let backed = CloudBackedSettingsStore(local: local, cloud: cloudSettings)
            settingsStorage = backed
            cloudControl = backed
        } else {
            settingsStorage = local
            cloudControl = nil
        }
        let settings = AppSettings(storage: settingsStorage, cloud: cloudControl)
        self.settings = settings
        // `local`, not `settingsStorage`: the reading position is device-local
        // by design, so it must not be handed the store that mirrors what it is
        // given through iCloud.
        let readingSession = ReadingSessionStore(storage: local)
        self.readingSession = readingSession
        // The retention picker feeds exactly this one argument. Changing it
        // later goes through `applyRetention()`, which takes effect at the next
        // prune rather than deleting anything on the tap.
        self.pruner = CachePruner(articles: store, policy: settings.retentionPolicy)
        self.favicons = FaviconLoader(feeds: store, session: session)
        self.sidebar = SidebarModel(feeds: store, articles: store)
        // Pane 2 gets the same queue, not the store's `setRead`. It is the only
        // thing in the app that changes read state on the user's behalf.
        self.articleList = ArticleListModel(
            articles: store,
            queue: queue,
            session: readingSession
        )
        // Withheld from a test launch for the same reason the credential store
        // above is: the key is a Keychain item shared by every launch on the
        // device, so binding the real one here reads the developer's own key
        // and lets a test leave one behind.
        let localServiceKeys = serviceKeys
            ?? ((uiTesting || Self.isHostingTests)
                ? EphemeralServiceKeyStore() : KeychainServiceKeyStore())
        let sharedServiceKeys = cloudServiceKeys
            ?? (usesRealCloud ? KeychainServiceKeyStore(scope: .iCloud) : nil)
        let serviceKeys: any ServiceKeyStoring
        if let cloudControl,
           let sharedServiceKeys,
           let mirroring = localServiceKeys as? any ServiceKeyMirroring {
            let mirrored = CloudBackedServiceKeyStore(
                local: mirroring,
                cloud: sharedServiceKeys,
                control: cloudControl
            )
            self.mirroredServiceKeys = mirrored
            serviceKeys = mirrored
        } else {
            self.mirroredServiceKeys = nil
            serviceKeys = localServiceKeys
        }
        self.serviceKeys = serviceKeys
        // Reads the service configuration at call time, so a URL typed into
        // Settings takes effect on the next extraction with nothing rebuilt.
        let extraction = FullTextExtractor(
            settings: settings,
            keys: serviceKeys,
            session: session
        )
        self.extraction = extraction
        // Pane 3 marks read on open, through that same queue.
        // Image text is left out of a test launch: it would fetch whatever
        // images a fixture names, and no test is about recognising them.
        self.reader = ArticleReaderModel(
            articles: store,
            queue: queue,
            extractor: extraction,
            imageText: (uiTesting || Self.isHostingTests) ? nil : ImageTextCounter(session: session),
            countsImageText: { [settings] in settings.countsImageText }
        )
        // `SystemLanguageModel.default` is the model that ships with the OS, and
        // there is no network call anywhere behind it. The
        // summarizer is built unconditionally — asking it for `availability` is
        // what decides whether the button is drawn, and on a simulator or a Mac
        // with Apple Intelligence off that answer is "no".
        //
        // Private Cloud Compute only in a build Apple's entitlement signs, since
        // using it without one crashes (#76). `ArticleSummaryModel` leaves it
        // alone until the reader chooses it.
        let onDevice = summarizer ?? ArticleSummarizer()
        #if PONDSCROLL_PCC
        let cloud: (any ArticleSummarizing)? = cloudSummarizer
            ?? PrivateCloudSummarizer(counter: onDevice)
        #else
        let cloud = cloudSummarizer
        #endif
        self.offersPrivateCloud = cloud != nil && onDevice.availability != .deviceNotEligible
        self.summary = ArticleSummaryModel(
            articles: store,
            summarizer: onDevice,
            cloudSummarizer: cloud,
            settings: settings
        )

        self.lastSyncedAt = defaults.object(forKey: Self.lastSyncDefaultsKey) as? Date
        // `self.`, because the parameter of the same name is the optional
        // override and this must read the store that was actually resolved.
        //
        // Always this device's own copy. If iCloud holds something else, the
        // change may have to empty the cache, which `init` can't do, so
        // `reconcileCloudAccount()` handles it from `RootView.task`.
        if let stored = try? self.credentialStore.load() {
            adopt(stored)
        }
    }

    // MARK: - UI testing

    /// Seeds the deterministic corpus, when the runner asked for it.
    ///
    /// Called from `RootView.task` ahead of `loadFromCache()` rather than from
    /// `init`, because the store is an actor and `init` isn't async. Both
    /// arguments are required: `-PondscrollUITesting` is what makes the
    /// container in-memory and suppresses the launch sync, and seeding an
    /// on-disk cache would write the developer's real one.
    func seedUITestFixtureIfRequested() async {
        guard isUITesting, UITestFixture.isRequested else { return }
        await UITestFixture.seed(into: store)
        // Both panes may already have read the store — `ArticleListView`'s
        // `.task(id: scope)` and this one start together, and whichever wins
        // decides what is on screen. Reloading here means the seed is what the
        // user sees whichever order they finished in; neither model observes
        // SwiftData, by design.
        await sidebar.load()
        await articleList.load()
    }

    // MARK: - Settings

    /// Hands the retention setting to the pruner.
    ///
    /// **Nothing is deleted here.** The new value applies at the next prune,
    /// which runs at the end of the next sync — the launch sync or a
    /// pull-to-refresh. Deferring it also means `never` can be picked, looked at,
    /// and changed again before anything irreversible happens.
    ///
    /// The same value bounds the read backfill, which the sync engine reads off
    /// the pruner rather than holding a second copy of.
    func applyRetention() {
        let policy = settings.retentionPolicy
        Task { await pruner.setPolicy(policy) }
    }

    /// Clears what earlier builds left in the shared cache and cookie store.
    /// Those belong to the whole process, so tests leave them alone.
    func purgeSharedSessionLeftovers() async {
        guard !isUITesting, !Self.isHostingTests else { return }
        await SharedSessionLeftovers.purge()
    }

    /// Hands the icon setting to the system.
    ///
    /// Called from two places: the Settings picker, so a tap takes effect; and
    /// `RootView.task`, so the stored choice is what the home screen shows after
    /// a restore. `AppIconChanger.apply` is a no-op when the icon is already
    /// right, so a normal launch shows no system alert.
    ///
    /// **Skipped under UI test.** A successful swap puts a system alert over the
    /// app that the runner didn't ask for and can't see coming, which would fail
    /// whatever assertion came next in an entirely unrelated test.
    func applyAppIcon() {
        guard !isUITesting, !Self.isHostingTests else { return }
        AppIconChanger.apply(settings.appIcon)
    }

    /// Starts listening for settings changed on another device.
    ///
    /// Called from `RootView.task`, not `init` — the observer captures `self`,
    /// and `NSUbiquitousKeyValueStore` only posts external changes to a process
    /// that has called `synchronize()` at least once.
    func beginObservingCloudSettings() {
        guard let cloudSettings, cloudObserver == nil else { return }
        cloudSettings.synchronize()
        cloudObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // `queue: .main` means this is already on the main thread; the
            // compiler needs telling.
            MainActor.assumeIsolated {
                guard let self, self.settings.isCloudSyncEnabled else { return }
                self.settings.reloadFromStorage()
            }
        }
    }

    // MARK: - iCloud account

    /// Whether the account on this device is shared with others right now, so
    /// removing it removes it everywhere.
    var isAccountSharedThroughCloud: Bool {
        settings.isCloudSyncEnabled && cloudCredentialStore != nil
    }

    /// What the iCloud toggle calls.
    ///
    /// Turning sync off writes nothing: this device already has its own copies
    /// of everything, and the shared ones still belong to the other devices.
    func setCloudSync(enabled: Bool) async {
        cloudSyncError = nil
        guard enabled else {
            accountConflict = nil
            settings.isCloudSyncEnabled = false
            return
        }
        // Asks for whatever iCloud has before anything is compared to it.
        cloudSettings?.synchronize()
        guard let cloudCredentialStore else {
            settings.isCloudSyncEnabled = true
            return
        }

        let shared: GReaderCredentials?
        do {
            shared = try cloudCredentialStore.load()
        } catch {
            cloudSyncError = Self.cloudKeychainFailure
            return
        }
        if let shared, let credentials, Self.isDifferentAccount(shared, from: credentials) {
            accountConflict = AccountConflict(thisDevice: credentials, iCloud: shared)
            return
        }
        // iCloud wins a same-account password difference too, so every device
        // ends up with one password. A stale one fails its next sign-in, and
        // typing the new one sends it to all of them.
        await finishEnablingCloudSync(keeping: shared ?? credentials)
    }

    /// The answer to `accountConflict`. Takes the conflict rather than reading
    /// the property, because the alert may already have cleared it by the time
    /// its button's action runs.
    func resolveAccountConflict(_ conflict: AccountConflict, keeping choice: AccountConflict.Choice) async {
        accountConflict = nil
        await finishEnablingCloudSync(
            keeping: choice == .iCloud ? conflict.iCloud : conflict.thisDevice
        )
    }

    func cancelAccountConflict() {
        accountConflict = nil
    }

    /// Publishes everything first and flips the toggle last, so a failure leaves
    /// sync off with nothing half done.
    private func finishEnablingCloudSync(keeping account: GReaderCredentials?) async {
        guard let cloudCredentialStore else { return }
        isChangingAccount = true
        defer { isChangingAccount = false }
        do {
            if let account { try cloudCredentialStore.save(account) }
            try mirroredServiceKeys?.publishMissingKeys()
        } catch {
            cloudSyncError = Self.cloudKeychainFailure
            return
        }
        mirroredServiceKeys?.refreshLocalCopies()
        settings.isCloudSyncEnabled = true
        if let account, account != credentials {
            await replaceAccount(with: account)
        }
    }

    /// Brings this device in line with iCloud Keychain.
    ///
    /// Keychain changes arrive with no notification, so this is called at launch,
    /// on returning to the foreground, and repeatedly while the sign-in sheet
    /// waits for an account.
    ///
    /// **A missing item means the account was removed.** Turning sync on always
    /// leaves an item in place when there is an account, and reads come from the
    /// device's own copy of the keychain rather than the network, so the item
    /// can't simply be late. The same is true if someone turns iCloud Keychain
    /// off and chooses to delete its items, which can't be told apart. A read
    /// that fails, such as on a locked device, throws and changes nothing.
    func reconcileCloudAccount() async {
        guard settings.isCloudSyncEnabled,
              let cloudCredentialStore,
              !isChangingAccount,
              !cacheClearState.isRunning else { return }

        mirroredServiceKeys?.refreshLocalCopies()

        let shared: GReaderCredentials?
        do {
            shared = try cloudCredentialStore.load()
        } catch {
            return
        }
        guard shared != credentials else { return }

        isChangingAccount = true
        defer { isChangingAccount = false }
        if let shared {
            await replaceAccount(with: shared)
        } else {
            // The session is still valid in memory, so this is the last chance
            // to send read state the removal would otherwise discard.
            await pushPendingChanges()
            await removeAccountFromThisDevice()
        }
    }

    /// Moves this device to an account another device chose.
    ///
    /// No login round trip, unlike `signIn`: the device that saved it already
    /// did one. The same account keeps its cache, as a rotated password does.
    private func replaceAccount(with candidate: GReaderCredentials) async {
        let isDifferent = Self.isDifferentAccount(
            candidate,
            from: credentials,
            cacheOwner: defaults.string(forKey: Self.cacheOwnerDefaultsKey)
        )
        if isDifferent, credentials != nil {
            await pushPendingChanges()
        }
        await stopSync()
        if isDifferent {
            // Dropped before the purge, for the reason `signIn` gives.
            syncEngine = nil
            await purgeCachedData()
        }
        try? credentialStore.save(candidate)
        adopt(candidate)
        await refresh(userInitiated: true)
    }

    private static let cloudKeychainFailure =
        "iCloud Keychain couldn't be reached, so sync wasn't turned on. Try again in a moment."

    // MARK: - Account

    /// Validates an account by actually logging in, then saves it.
    ///
    /// Returns a message to show inline, or nil on success. Nothing is written
    /// to the Keychain until the server has accepted the credentials — a saved
    /// account that doesn't work is worse than no account, because the sign-in
    /// sheet is what asks for a working one.
    func signIn(address: String, username: String, password: String) async -> String? {
        let url: URL
        switch ServerAddress.parse(address) {
        case .success(let parsed): url = parsed
        case .failure(let error): return error.localizedDescription
        }
        isChangingAccount = true
        defer { isChangingAccount = false }

        let candidate = GReaderCredentials(
            serverURL: url,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )

        // Read before the Keychain is written, because that is what replaces it.
        let isDifferentAccount = Self.isDifferentAccount(
            candidate,
            from: credentials,
            cacheOwner: defaults.string(forKey: Self.cacheOwnerDefaultsKey)
        )

        do {
            let client = try GReaderClient(credentials: candidate, session: session)
            try await client.authenticate()
            // iCloud first. Saved only locally, the old shared account would
            // replace this one at the next reconcile.
            if isAccountSharedThroughCloud { try cloudCredentialStore?.save(candidate) }
            try credentialStore.save(candidate)
        } catch {
            return error.localizedDescription
        }

        // Unconditionally, and before anything else touches the store: the sync
        // in flight belongs to the credentials being replaced. On the
        // different-account path it is about to write a removed account's
        // articles; on the rotated-password path it is the *old* password's
        // sync, which the closing `refresh` below would otherwise join through
        // `syncTask` and report as this sign-in's result — a rotation that
        // lands looking like a failed sync, with no sync of the new password
        // running at all.
        await stopSync()

        // A new password for the same account keeps its cache: the articles are
        // the same articles. A different server or user does not — see
        // `purgeCachedData`. Purged after the login succeeded, so a typo in the
        // address can't cost the cache the working account still needs.
        if isDifferentAccount {
            // Dropped *before* the purge, for the reason `signOut` drops it
            // before its own: `purgeCachedData` suspends four times, `stopSync`
            // has just cleared `syncTask`, and a refresh arriving in that window
            // would build a fresh sync on the engine still bound to the account
            // being replaced — writing its articles back after the delete and
            // handing them to the new account, which has no way to tell them
            // apart. With no engine, `sync()` bails instead.
            //
            // `credentials` deliberately stays: `needsAccount` is derived from
            // it, and emptying it here would put the sign-in sheet's own
            // dismissal state and Pane 1's server name through a flicker for a
            // window that is about to close. Nothing writes the store off it.
            syncEngine = nil
            await purgeCachedData()
        }

        adopt(candidate)
        await refresh(userInitiated: true)
        return nil
    }

    /// Whether signing in with `candidate` replaces the account rather than
    /// updating it.
    ///
    /// The server and the username are the identity; the password is not. Typing
    /// a rotated API password for the same account must keep the cache — those
    /// are the same articles on the same server, and re-downloading them would
    /// be the price of a password change.
    ///
    /// With no existing credential the answer is *different*, which is what
    /// makes this safe after a sign-out.
    nonisolated static func isDifferentAccount(
        _ candidate: GReaderCredentials,
        from existing: GReaderCredentials?,
        cacheOwner: String? = nil
    ) -> Bool {
        if let existing {
            return existing.serverURL != candidate.serverURL
                || existing.username != candidate.username
        }
        // Nothing to compare against — a sign-out, a first launch, or a Keychain
        // read that failed. The stored owner is the tiebreak: it names the
        // account the cache was built for, so a candidate that matches it is
        // signing back in to its own articles rather than inheriting someone
        // else's. Absent or mismatched, the answer stays *different* — the
        // schema has no account scoping to sort it out after the fact, and
        // purging is the only answer that can't silently merge two accounts.
        guard let cacheOwner else { return true }
        return cacheOwner != owner(of: candidate)
    }

    /// The cache-owner marker for a set of credentials. Server and username
    /// only: the password is not identity, and a rotated one must still match.
    private nonisolated static func owner(of credentials: GReaderCredentials) -> String {
        "\(credentials.serverURL.absoluteString)|\(credentials.username)"
    }

    /// Removes the account and deletes everything it cached.
    ///
    /// Kept and *not* deleted: the app's own settings, and the supplemental
    /// service API keys. Neither belongs to the FreshRSS account — the keys are
    /// the user's own subscriptions to other services, and wiping settings would
    /// also push the defaults out over iCloud to every other device.
    ///
    /// **With sync on, this removes the account from every device.** The shared
    /// item goes too, and each other device follows at its next reconcile. The
    /// confirmation in Settings says so.
    ///
    /// The in-flight sync is stopped first, and waited for. It holds its own
    /// reference to the engine and the store, so clearing them here would not
    /// keep it from writing the removed account's articles back *after* the
    /// purge — restoring the cache, and the last-synced stamp with it.
    ///
    /// The Keychain item goes next. If the purge somehow fails, the app is left
    /// with no account and a stale cache the sign-in sheet is in front of, which
    /// is recoverable; the reverse — an account whose cache was deleted from
    /// under it — reads as a sync that lost everything.
    func signOut() async {
        isChangingAccount = true
        defer { isChangingAccount = false }
        await stopSync()
        if isAccountSharedThroughCloud { try? cloudCredentialStore?.clear() }
        await removeAccountFromThisDevice()
    }

    /// The part of `signOut` every device does. A device following a removal
    /// made elsewhere stops here, without touching the shared item: by now it
    /// could already hold the next account another device signed in to.
    private func removeAccountFromThisDevice() async {
        await stopSync()
        try? credentialStore.clear()
        credentials = nil
        syncEngine = nil
        await purgeCachedData()
    }

    /// Empties the cache and rebuilds it from the server, keeping the account.
    ///
    /// The end state is the one removing and re-adding the account produces —
    /// every article, feed, folder, extraction, summary and icon re-downloaded
    /// — without the credential dance, and without the one thing that removal
    /// gets wrong. Removal takes unsent read/unread changes with it. This
    /// pushes them first and **stops if they can't be sent**: the queue rows
    /// are still in the store when it returns, so a clear attempted offline
    /// costs nothing and can be retried.
    ///
    /// No sync-engine change is needed for the rebuild. `SyncEngine.sync()`
    /// holds no cursor and no watermark — it pulls the tree, then fetches
    /// bodies for whatever `existingIDs` doesn't return — so against an empty
    /// store an ordinary refresh *is* a full download. That is also why the
    /// user is not asked to relaunch: the app repopulates in place.
    ///
    /// What does not come back: read articles the retention window no longer
    /// covers, and any article the server itself has since dropped. Both are
    /// true of removing the account as well; the confirmation text says so.
    func clearCache() async {
        guard !cacheClearState.isRunning else { return }
        guard let credentials else {
            cacheClearState = .failed("There is no account to rebuild the cache from.")
            return
        }
        guard let client = try? GReaderClient(credentials: credentials, session: session) else {
            cacheClearState = .failed("The account's server address can't be used.")
            return
        }

        // Stopped and *waited for*, for the reason `signOut` gives: the sync in
        // flight holds its own reference to the store and would write rows back
        // after the delete. Safe to call here for the reason `stopSync`
        // documents — this is driven from Settings and is not reachable from
        // inside `performRefresh`.
        await stopSync()

        cacheClearState = .pushing
        let push = await queue.drain(pushingTo: client)
        if let failure = push.failure {
            // The abort the user chose. Nothing has been deleted and the
            // unpushed operations are still rows in the store, so this is a
            // postponement rather than a loss — which is what the wording has
            // to convey, or it reads as the clear having half happened.
            let count = push.remaining
            let noun = count == 1 ? "change" : "changes"
            cacheClearState = .failed(
                "\(count) unsent \(noun) couldn't reach the server, so nothing was cleared — "
                    + "clearing now would throw them away. Try again once the server is reachable. "
                    + "(\(failure))"
            )
            return
        }

        cacheClearState = .clearing
        let purgeFailure = await purgeCachedData()
        // Written back after a failed delete as well as a successful one.
        // `purgeCachedData` forgets which account the cache belonged to because
        // its other two callers are removing that account; this one keeps it.
        // Left missing, the next sign-in with these same credentials reads an
        // absent owner as a *different* account — see `isDifferentAccount` —
        // and purges the cache this method has just rebuilt.
        //
        // Conditional on the account still being the one this run started
        // against. Settings leaves Remove Account tappable during the rebuild
        // stage, and a sign-out landing in one of the suspensions above would
        // otherwise have this stamp a marker naming an account that no longer
        // exists, for a cache that no longer exists either.
        if self.credentials == credentials {
            defaults.set(Self.owner(of: credentials), forKey: Self.cacheOwnerDefaultsKey)
        }
        if let purgeFailure {
            cacheClearState = .failed(purgeFailure)
            return
        }

        cacheClearState = .resyncing
        await refresh(userInitiated: true)
        // The rebuild's own verdict, not an assumption. `refresh` swallows a
        // failed pull into `syncState`, and reporting `finished` over top of it
        // would tell the user the cache was rebuilt when it is still empty.
        if case .failed(let message) = syncState {
            cacheClearState = .failed(
                "The cache was cleared, but the download didn't finish. "
                    + "Pull to refresh to try again. (\(message))"
            )
        } else {
            cacheClearState = .finished
        }
    }

    /// Empties the cache and everything derived from it.
    ///
    /// The store is the bulk of it: articles carry their extracted full text and
    /// their AI summary, and feeds carry their downloaded icon, so all three go
    /// with the rows. What's left is the state held outside the store — the
    /// favicon loader's per-launch lists, the decoded icons, the last-synced
    /// stamp, and the two panes that are already showing what has just been
    /// deleted.
    /// Returns why the delete failed, or nil. `signOut` and `signIn` ignore it —
    /// both are already reporting through `syncState`, which this sets — but a
    /// cache clear has to know, because it is about to claim the rebuild that
    /// follows started from an empty store.
    @discardableResult
    private func purgeCachedData() async -> String? {
        var failure: String?
        do {
            try await store.deleteEverything()
        } catch {
            failure = "The cached articles couldn't be deleted. (\(error.localizedDescription))"
        }

        await favicons.forgetEverything()
        FeedIconCache.shared.removeAll()
        lastSyncedAt = nil
        defaults.removeObject(forKey: Self.lastSyncDefaultsKey)
        // The cache it named has just stopped existing.
        defaults.removeObject(forKey: Self.cacheOwnerDefaultsKey)
        // Every value in it names something that has just stopped existing.
        readingSession.clear()
        syncState = failure.map { SyncState.failed($0) } ?? .idle

        // Both panes read the store on demand and observe nothing, so an empty
        // cache is only on screen once they've been told to look again.
        await sidebar.load()
        await articleList.load()
        // Pane 3 is a view on `path`, which `RootView` pops on this change.
        cacheGeneration += 1
        return failure
    }

    /// Builds the client and the sync engine for a set of credentials.
    ///
    /// All four sync objects share the one store, which is the whole point of
    /// doing this in a single place.
    private func adopt(_ credentials: GReaderCredentials) {
        guard let client = try? GReaderClient(credentials: credentials, session: session)
        else { return }
        self.credentials = credentials
        // Written here rather than at sign-in, so a launch that restores an
        // account from the Keychain also restores the marker a previous version
        // never wrote.
        defaults.set(Self.owner(of: credentials), forKey: Self.cacheOwnerDefaultsKey)
        self.syncEngine = SyncEngine(
            api: client,
            articles: store,
            feeds: store,
            queue: queue,
            pruner: pruner
        )
    }

    // MARK: - Sync

    /// Pull-to-refresh, the toolbar button, and the launch sync all land here.
    ///
    /// The sidebar is reloaded whether or not the sync succeeded: a failed pull
    /// still leaves the cache readable, and a push that went through before the
    /// pull failed has already changed the counts.
    /// A second caller joins the run already in flight rather than starting an
    /// interleaved one: two pull-to-refreshes are two writers against one store.
    func refresh(userInitiated: Bool) async {
        // A cache clear is draining the queue or emptying the store, and both
        // need to be the only writer. Returning rather than joining is the
        // right answer twice over: there is no sync in flight to join, and the
        // rebuild this caller wants is already queued behind the purge.
        //
        // `isPurging`, not `isRunning` — the clear's own last stage calls this
        // method, and guarding on the whole run would have it wait for itself.
        if cacheClearState.isPurging { return }
        // Issue #77. Held rather than dropped: `catchUpOnDeferredWork` runs it.
        if !userInitiated && prefersReducedResourceUsage {
            isRefreshDeferred = true
            return
        }
        if let syncTask {
            // Joining skips `performRefresh`, and with it the only thing
            // `userInitiated` controls — so it happens here or not at all. A
            // user pulling to refresh is entitled to another go at an icon whose
            // host was down whether or not a sync was already running.
            if userInitiated { await favicons.retryFailures() }
            return await syncTask.value
        }
        let task = Task { await self.performRefresh(userInitiated: userInitiated) }
        syncTask = task
        await task.value
        // Only if it is still ours — a sign-out may have cleared it and a later
        // refresh may already have claimed the slot.
        if syncTask == task { syncTask = nil }
    }

    /// Cancels the sync in flight and waits for it to actually stop.
    ///
    /// Awaiting the value is the point: a purge has to know the other writer has
    /// stopped, not merely been asked to. Cancellation is cooperative, so the
    /// task is still running — and still holding the store — until it returns.
    ///
    /// **Never call this from inside the sync.** It awaits the task it has just
    /// cancelled, so a caller running *on* that task waits for itself and hangs
    /// the main actor — a frozen app, with no error and nothing in the log.
    /// Every caller today is `signIn` or `signOut`, both driven from Settings
    /// and neither reachable from `performRefresh`. The one that would break it
    /// is the obvious next thing to write: a 401 mid-sync that signs the user
    /// out. Route that through a flag the sync checks on its way out instead.
    private func stopSync() async {
        guard let task = syncTask else { return }
        task.cancel()
        await task.value
        syncTask = nil
    }

    /// Runs whatever reduced resource usage held back, once it no longer
    /// applies. Issue #77.
    ///
    /// Called as the app comes back to the foreground, not when the preference
    /// clears. Apple's documentation for `systemPrefersReducedResourceUsage`
    /// says to avoid starting expensive work in response to it changing, and a
    /// preference that flips back and forth would otherwise sync on every flip.
    /// Until then a pull-to-refresh still works, and satisfies this as well.
    func catchUpOnDeferredWork() async {
        guard !prefersReducedResourceUsage else { return }
        if isRefreshDeferred {
            // Runs the backfill as well, so the icons need no second look.
            await refresh(userInitiated: false)
        } else if isIconBackfillDeferred {
            isIconBackfillDeferred = false
            await loadMissingIcons()
        }
    }

    private func performRefresh(userInitiated: Bool) async {
        // Whatever was held back, this run does.
        isRefreshDeferred = false
        isIconBackfillDeferred = false
        if userInitiated {
            // A user pulling to refresh is entitled to another go at an icon
            // whose host was down. An automatic refresh isn't.
            await favicons.retryFailures()
        }
        await sync()
        guard !Task.isCancelled else { return }
        await sidebar.load()
        await loadMissingIcons()
    }

    /// Sends queued read/unread changes, and does nothing else.
    ///
    /// Issue #69: read state is local-first, so a session that ends without a
    /// sync leaves it on the device and the user's other device keeps showing
    /// articles they have already read. `BackgroundPush` calls this as the app
    /// leaves the foreground.
    ///
    /// **A push, not a sync.** The pull is what makes a sync expensive, and it
    /// rewrites the cache for a screen nobody is looking at; the queue drain is
    /// the entire fix. It also keeps `lastSyncedAt` where it is, which is honest
    /// — nothing was pulled — and stops `ArticleListView` from re-grouping a
    /// list that has gone off screen.
    ///
    /// Runs through the same `syncTask` slot as `refresh(userInitiated:)`, so a
    /// pull-to-refresh arriving on the way back in joins this rather than
    /// interleaving a second drain against the same rows. The cost, stated
    /// plainly: that one pull-to-refresh then gets a push and no pull, and the
    /// user has to pull again. It is the narrow window between foregrounding
    /// and a push finishing, it costs a gesture rather than any data, and the
    /// alternative — a second slot, or a slot that knows what kind of work it
    /// holds — buys a re-check-after-await race in the one place this class
    /// cannot afford one.
    func pushPendingChanges() async {
        // A cache clear owns the queue while it runs — the same reason
        // `refresh` steps aside, and here it matters more: `pushing` is a drain
        // already in flight against these exact rows.
        if cacheClearState.isPurging { return }
        if let syncTask {
            // Joined rather than skipped, because a sync drains the queue as its
            // first act — so waiting for it *is* the push. Skipping would also
            // release the background assertion the caller is holding and let the
            // system suspend the app mid-request.
            //
            // The gap this leaves: a change made after that sync's drain and
            // before it finishes waits for the next launch. That is exactly
            // today's behaviour, so it is a case this doesn't improve rather
            // than one it breaks.
            return await syncTask.value
        }
        // No await between the check above and the claim below, deliberately —
        // `refresh` is built the same way, and it is what makes taking the slot
        // atomic on the main actor.
        let task = Task { await self.performPendingPush() }
        syncTask = task
        await task.value
        if syncTask == task { syncTask = nil }
    }

    private func performPendingPush() async {
        // The same rule the launch sync follows in `RootView`: a UI-test run
        // must not reach the network. Stated here rather than at the scene-phase
        // hook so it sits on the thing that actually makes the request.
        guard !isUITesting else { return }
        guard let credentials,
              let client = try? GReaderClient(credentials: credentials, session: session)
        else { return }

        // Asked before anything is built or sent, so an app closed with nothing
        // marked makes no request at all — which is the common case, and the
        // one that has to stay free.
        guard let queued = try? await queue.pending(), !queued.isEmpty else { return }

        let push = await queue.drain(pushingTo: client)
        guard !Task.isCancelled else { return }
        // Only a failure is reported. A push that worked has nothing to say and
        // would only overwrite whatever the last sync left on the banner; one
        // that didn't is why the reader's other device is still out of date, and
        // they find that out when they come back.
        if let failure = push.failure {
            syncState = .unsentChanges(push.remaining, failure)
        }
    }

    /// Reads the cache without touching the network. Used on appear so the
    /// sidebar is populated before the first sync returns.
    func loadFromCache() async {
        await sidebar.load()
        // Issue #77. The refresh that normally follows does the backfill too,
        // but it may be held as well, or not follow at all without an account.
        if prefersReducedResourceUsage {
            isIconBackfillDeferred = true
            return
        }
        await loadMissingIcons()
    }

    private func sync() async {
        guard let syncEngine else {
            syncState = .failed("No account is set up yet.")
            return
        }

        syncState = .syncing
        do {
            let report = try await syncEngine.sync()
            lastSyncedAt = .now
            defaults.set(lastSyncedAt, forKey: Self.lastSyncDefaultsKey)
            syncState = SyncState.afterSuccessfulPull(report)
        } catch {
            // Sign-out or a new sign-in stopped us; it owns `syncState` and the
            // store from here, and the account this ran against may be gone.
            //
            // Two spellings mean that, and only testing the first left the
            // second reporting a failure nobody was waiting for:
            // `Task.checkCancellation` throws `CancellationError`, while a
            // request cancelled in flight comes back from `URLSession` as
            // `URLError.cancelled`. That was harmless only because every cancel
            // site happens to purge afterwards, which overwrites `syncState` —
            // a coincidence of the current call sites rather than a rule any of
            // them state.
            if error is CancellationError { return }
            if let urlError = error as? URLError, urlError.code == .cancelled { return }
            syncState = .failed(error.localizedDescription)
        }
    }

    /// Downloads any favicon the store hasn't got bytes for, then reloads only
    /// if something was actually written.
    private func loadMissingIcons() async {
        guard await favicons.fetchMissing(
            for: sidebar.feedSnapshots,
            // Host *and* port: a server the user configured on a non-standard
            // port serves its own icons from that port, and one configured on
            // 443 must not have an icon URL reach a different one.
            from: credentials.map(\.serverURL).flatMap(FaviconLoader.authority(of:))
        ) else { return }
        await sidebar.load()
    }
}
