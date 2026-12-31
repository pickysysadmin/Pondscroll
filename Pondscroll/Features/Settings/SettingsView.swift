//
//  SettingsView.swift
//  Pondscroll
//

import SwiftUI

/// The Settings screen.
///
/// Presented as a sheet from Pane 1's gear on iOS, and as the `Settings` scene
/// on ⌘, on macOS — the gear isn't drawn there at all, because
/// `ToolbarItem(placement: .navigation)` lands it in the unified window toolbar
/// beside Pane 2's title rather than over the sidebar.
///
/// Every section reads and writes `environment.settings`. The account section is
/// Chunk 4's `AccountView`, presented unchanged: it already prefills, validates
/// by a real login, and refuses to dismiss while no account exists.
struct SettingsView: View {

    @Environment(AppEnvironment.self) private var environment

    /// Typed text per service, kept out of the model until it parses. What gets
    /// stored — and mirrored to iCloud — is always a valid https URL or nothing.
    @State private var serviceDrafts: [FullTextService: String] = [:]
    @State private var serviceErrors: [FullTextService: String] = [:]
    @State private var isShowingAccount = false
    @State private var isShowingAcknowledgements = false
    @State private var isShowingSupport = false
    /// Deleting the cache is not undoable, so it goes through an alert that
    /// names what goes.
    @State private var isConfirmingRemoval = false
    /// Clearing the cache is not undoable either — the download it replaces the
    /// cache with may not return read articles that have aged out of retention.
    @State private var isConfirmingCacheClear = false

    /// Typed key, never a loaded one. **Nothing here ever reads a stored key
    /// back out** — the row binds to `hasStoredKey`, which asks the Keychain
    /// whether the item exists and never for its data, so the secret does not
    /// enter the view layer at all.
    @State private var apiKeyDraft = ""
    @State private var hasStoredKey = false
    /// The host the stored key is pinned to, or nil when there is no key or it
    /// has yet to adopt one.
    @State private var keyHost: String?
    @State private var keyError: String?

    /// The typed reading rate, kept out of the model until it parses — the same
    /// reason `serviceDrafts` exists. Seeded by `loadDrafts`.
    @State private var wordsPerMinuteDraft = ""
    @FocusState private var isWordsPerMinuteFocused: Bool


    private var settings: AppSettings { environment.settings }

    var body: some View {
        @Bindable var settings = environment.settings

        return Form {
            accountSection
            appearanceSection($settings)
            readingSection($settings)
            cacheSection($settings)
            fullTextSection
            servicesSection
            aiSection($settings)
            cloudSection
            aboutSection
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        #if os(macOS)
        // AppKit hands a new window's focus to its first text field, so the
        // Settings window opened with the reading rate selected, one keystroke
        // from being typed over. A Mac settings window opens with nothing
        // focused. Async, so it runs after AppKit has made its choice.
        .onAppear { DispatchQueue.main.async { isWordsPerMinuteFocused = false } }
        #endif
        .accessibilityIdentifier("settings.root")
        // Here rather than on the support screen, because its button only exists
        // once this has found something to sell.
        .task { await environment.tips.loadOffers() }
        .sheet(isPresented: $isShowingAccount) {
            AccountView()
        }
        .sheet(isPresented: $isShowingAcknowledgements) {
            AcknowledgementsView()
        }
        .sheet(isPresented: $isShowingSupport) {
            SupportView(store: environment.tips)
        }
        .alert(
            environment.isAccountSharedThroughCloud
                ? "Remove this account from all your devices?" : "Remove this account?",
            isPresented: $isConfirmingRemoval
        ) {
            Button("Remove Account", role: .destructive) {
                // Not dismissed first: `RootView` puts the sign-in sheet up the
                // moment the account goes, and dismissing this one on the way
                // out would clear the slot it was just assigned.
                Task { await environment.signOut() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if environment.isAccountSharedThroughCloud {
                Text("iCloud sync is on, so this signs out every device using this account the next time it opens Pondscroll. Each one deletes its cached articles, feeds and folders, along with downloaded full text and saved summaries. Read or unread changes a device hasn't sent to the server yet can be lost. Nothing on the server changes.")
            } else {
                Text("Every cached article, feed and folder is deleted from this device, along with downloaded full text, saved summaries and any read or unread change still waiting to be sent to the server. Nothing on the server changes.")
            }
        }
        .alert(
            "Which account should this device use?",
            isPresented: Binding(
                get: { environment.accountConflict != nil },
                set: { if !$0 { environment.cancelAccountConflict() } }
            ),
            presenting: environment.accountConflict
        ) { conflict in
            Button("Use iCloud's Account") {
                Task { await environment.resolveAccountConflict(conflict, keeping: .iCloud) }
            }
            .accessibilityIdentifier("settings.icloud.conflict.useICloud")
            Button("Keep This Device's Account") {
                Task { await environment.resolveAccountConflict(conflict, keeping: .thisDevice) }
            }
            .accessibilityIdentifier("settings.icloud.conflict.keepDevice")
            Button("Cancel", role: .cancel) {}
        } message: { conflict in
            Text("This device uses \(Self.describe(conflict.thisDevice)). iCloud has \(Self.describe(conflict.iCloud)).\n\nUsing iCloud's account deletes this device's cache. Keeping this device's account replaces the one in iCloud, and your other devices switch to it and delete their caches. Either way, read or unread changes a device hasn't sent yet can be lost.")
        }
        .alert("Clear the cache?", isPresented: $isConfirmingCacheClear) {
            Button("Clear Cache", role: .destructive) {
                Task { await environment.clearCache() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything cached on this device is deleted and downloaded again from the server — articles, feeds, folders, icons, downloaded full text and saved summaries. Your account stays signed in. Any read or unread change still waiting to be sent is sent first; if it can't be sent, nothing is cleared. Read articles older than your Keep Read Items setting will not come back.")
        }
        // Nothing is pruned by picking a value; this only tells the pruner which
        // one the next prune should use. See `AppEnvironment.applyRetention`.
        .onChange(of: settings.retentionPolicy) { environment.applyRetention() }
        // Unlike retention, this one is meant to take effect on the tap.
        .onChange(of: settings.appIcon) { environment.applyAppIcon() }
        .onAppear(perform: loadDrafts)
        // iCloud can change a value or a key while this screen holds a draft of
        // it. `loadDrafts` only fills in what's missing, so clear them first.
        .onChange(of: settings.reloadGeneration) {
            serviceDrafts = [:]
            loadDrafts()
        }
    }

    private static func describe(_ account: GReaderCredentials) -> String {
        // origin-rule: only names the account.
        "\(account.username) on \(account.serverURL.host() ?? account.serverURL.absoluteString)"
    }

    // MARK: - Account

    private var accountSection: some View {
        Section {
            LabeledContent("Server") {
                Text(environment.credentials?.serverURL.absoluteString ?? "Not signed in")
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("settings.account.server")
            }
            LabeledContent("Username") {
                Text(environment.credentials?.username ?? "—")
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .accessibilityIdentifier("settings.account.username")
            }
            // Signing in is offered only when there is no account. Switching
            // servers goes through Remove Account first, on purpose: a
            // straight swap would leave one server's cached articles under
            // another's credentials, and removal is the one path that clears
            // them.
            if environment.needsAccount {
                Button("Sign In") {
                    isShowingAccount = true
                }
                .accessibilityIdentifier("settings.account.signIn")
            } else {
                Button("Remove Account", role: .destructive) {
                    isConfirmingRemoval = true
                }
                // A cache clear is a delete followed by a download from this
                // account's server. Removing the account underneath it leaves
                // the run with nothing to rebuild from, and the confirmation
                // it just showed would have described a purge that had already
                // happened.
                .disabled(environment.cacheClearState.isRunning)
                .accessibilityIdentifier("settings.account.remove")
            }
        } header: {
            Text("Account")
        } footer: {
            if environment.isAccountSharedThroughCloud {
                Text("Removing the account removes it from all your devices using iCloud sync, and deletes everything cached on them. Your settings and any service API keys are kept.")
            } else {
                Text("Removing the account deletes everything cached on this device. Your settings and any service API keys are kept.")
            }
        }
    }

    // MARK: - Appearance

    private func appearanceSection(_ settings: Bindable<AppSettings>) -> some View {
        Section {
            // Two segmented pickers of near-identical words — "Light" and
            // "Dark" appear in both — so each needs its own name on screen. A
            // `Picker` label is the obvious place for it and the wrong one: a
            // segmented picker in a `Form` hides its label on iOS, which is
            // where both of these are read. `Spacing.small` above the control is
            // the retention slider's arrangement, not a new one.
            VStack(alignment: .leading, spacing: Spacing.small) {
                Text("App Theme")
                    .foregroundStyle(Palette.primaryText)

                Picker("App Theme", selection: settings.theme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                // Kept as the picker's label rather than deleted, so VoiceOver
                // still announces which of the two this is; `labelsHidden` drops
                // it from the screen only, and stops macOS drawing it twice.
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.appearance.theme")
            }

            // Only where there is something to apply it to. macOS has no
            // alternate-icon API — see `AppIconChanger` — so the row is absent
            // there rather than present and inert.
            if AppIconChanger.isSupported {
                VStack(alignment: .leading, spacing: Spacing.small) {
                    Text("Icon Theme")
                        .foregroundStyle(Palette.primaryText)

                    Picker("Icon Theme", selection: settings.appIcon) {
                        ForEach(AppIcon.allCases) { icon in
                            Text(icon.displayName).tag(icon)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.appearance.appIcon")
                }
            }
        } header: {
            Text("Appearance")
        }
    }

    // MARK: - Reading

    /// The rate the reader estimates from, and where it draws how far through an
    /// article you are.
    ///
    /// The placement picker is the one control here that writes the model
    /// through a binding, which is why the parameter exists at all: the rate's
    /// field binds to a draft and its reset button calls a method.
    ///
    /// **The parameter is `bindable`, not `settings`, unlike every other section
    /// in this file.** Those sections use nothing but bindings, so shadowing the
    /// `settings` property costs them nothing. This one also reads plain values
    /// — `isWordsPerMinuteDefault`, and the rate the draft is seeded from — and
    /// on a `Bindable` those come back as `Binding`s instead.
    private func readingSection(_ bindable: Bindable<AppSettings>) -> some View {
        Section {
            // Typed, not picked: the nine presets this replaced could not name
            // the rate someone actually reads at. Held as a draft for the reason
            // the service URLs are — committing per keystroke would clamp "25"
            // on its way to "250", and would sync every intermediate digit to
            // iCloud.
            LabeledContent("Words Per Minute") {
                TextField("Words Per Minute", text: $wordsPerMinuteDraft)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .focused($isWordsPerMinuteFocused)
                    .onSubmit(commitWordsPerMinute)
                    .accessibilityIdentifier("settings.reading.wordsPerMinute")
            }

            Button("Reset to Default") {
                settings.resetWordsPerMinute()
                // The draft is what the field shows, so it has to follow the
                // model back to 250 — otherwise the next commit would type the
                // old rate straight back in.
                wordsPerMinuteDraft = String(settings.wordsPerMinute)
            }
            .disabled(settings.isWordsPerMinuteDefault)
            .accessibilityIdentifier("settings.reading.reset")

            Toggle("Count Words in Images", isOn: bindable.countsImageText)
                .accessibilityIdentifier("settings.reading.countsImageText")

            // The Appearance pickers' arrangement, for the reason given there:
            // a segmented picker in a `Form` hides its own label on iOS, so the
            // name has to be drawn above the control rather than by it.
            VStack(alignment: .leading, spacing: Spacing.small) {
                Text("Progress Indicator")
                    .foregroundStyle(Palette.primaryText)

                Picker("Progress Indicator", selection: bindable.progressPlacement) {
                    ForEach(ReadingProgressPlacement.allCases) { placement in
                        Text(placement.displayName).tag(placement)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.reading.progressPlacement")
            }
        } header: {
            Text("Reading")
        } footer: {
            Text("Sets the rate the reader's estimated read time is calculated at. Accepts \(ReadingSpeed.range.lowerBound)–\(ReadingSpeed.range.upperBound); the default is \(ReadingSpeed.default). Count Words in Images uses on-device text recognition (OCR) to count the words in an article that is mostly pictures, which is useful for web comics. The progress indicator shows how far through an article you are, under the toolbar or along the reader's bar.")
        }
        // The number key pad has no return key and macOS gives a form field none
        // either, so `onSubmit` alone would strand a typed rate — the same gap
        // the services section covers with an explicit Apply button. Losing
        // focus is the one event both platforms raise, so it commits here.
        .onChange(of: isWordsPerMinuteFocused) { _, isFocused in
            if !isFocused { commitWordsPerMinute() }
        }
    }

    /// Parses the typed rate, clamps it, and echoes back what was stored.
    ///
    /// Text that is not a number at all — or is empty, which is what clearing
    /// the field to retype leaves — keeps the current rate rather than becoming
    /// one. Only a number the user actually typed can change it.
    private func commitWordsPerMinute() {
        let typed = wordsPerMinuteDraft.trimmingCharacters(in: .whitespaces)
        if let rate = Int(typed) {
            settings.wordsPerMinute = ReadingSpeed.clamped(rate)
        }
        // Unconditional, so a clamped 9999 and a rejected "abc" both leave the
        // field showing the rate that is actually in force.
        wordsPerMinuteDraft = String(settings.wordsPerMinute)
    }

    // MARK: - Cache

    private func cacheSection(_ settings: Bindable<AppSettings>) -> some View {
        Section {
            // A menu, not a segmented control: eight options is well past what
            // segments can hold legibly on an iPhone. Unlike the slider it
            // replaces, every value here is reachable by a tap that names it —
            // which is what makes `Always` and `Never` testable at all.
            Picker("Keep Read Items", selection: settings.retentionPolicy) {
                ForEach(RetentionPolicy.allCases) { policy in
                    Text(policy.displayName).tag(policy)
                }
            }
            .accessibilityIdentifier("settings.cache.retention")

            // The proportionate purge. Before this, the only way to drop a
            // cached body was to remove the account — which also takes the
            // credentials, the unsent read state and every other account-scoped
            // thing with it. This lands on the same end state and keeps the
            // account.
            Button("Clear Cache", role: .destructive) {
                isConfirmingCacheClear = true
            }
            .disabled(environment.cacheClearState.isRunning)
            .accessibilityIdentifier("settings.cache.clear")

            if let message = environment.cacheClearState.message {
                // In-line rather than modal: the rebuild is a full download and
                // the rest of the app stays usable while it runs, repopulating
                // as the sync writes. Same shape as the Full Text section's
                // status line above.
                HStack(spacing: Spacing.small) {
                    if environment.cacheClearState.isRunning {
                        ProgressView().controlSize(.small)
                    }
                    Text(message)
                        .font(Typography.syncStatus)
                        .foregroundStyle(Palette.secondaryText)
                }
                .accessibilityIdentifier("settings.cache.clear.status")
            }
        } header: {
            Text("Cache")
        } footer: {
            Text("Controls how long read articles are cached on device after being read.")
        }
    }

    // MARK: - Full text

    private var fullTextSection: some View {
        Section {
            LabeledContent("Readability") {
                Text(BundledReadability.version)
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityIdentifier("settings.fulltext.version")
            }
        } header: {
            Text("Full Text")
        } footer: {
            Text("Library used for on-device full text extraction.")
        }
    }

    // MARK: - Supplemental services

    private var servicesSection: some View {
        Section {
            ForEach(FullTextService.allCases) { service in
                serviceRow(service)
            }

            // Offered only once there's more than one extractor to pick from:
            // with no service configured the picker would have a single row and
            // nothing to say, the same rule the reader's long-press menu follows.
            if environment.extraction.availableSources.count > 1 {
                Picker("Default", selection: defaultSourceBinding) {
                    ForEach(environment.extraction.availableSources) { source in
                        Text(source.displayName).tag(source)
                    }
                }
                .accessibilityIdentifier("settings.service.default")
            }
        } header: {
            Text("Supplemental Services")
        } footer: {
            Text("Optional self-hosted full text extractors. TLS is required.")
        }
    }

    /// Reads through the extractor rather than straight off the setting, so the
    /// row shows the source a tap would actually run: a stored default whose
    /// service has been switched off resolves to on-device, and the picker isn't
    /// left pointing at a row that isn't in its own list. Writes go to the
    /// setting, which keeps the choice if the service comes back.
    private var defaultSourceBinding: Binding<ExtractionSource> {
        Binding(
            get: { environment.extraction.defaultSource },
            set: { settings.defaultExtractionSource = $0 }
        )
    }

    /// One row per control rather than a `VStack` in a single row.
    ///
    /// A `Form` row that contains a `Toggle` takes the whole row's taps to the
    /// toggle, so on iPad the URL field inside the same row never became first
    /// responder — tapping it flipped the switch instead. Separate rows, and
    /// each control gets its own hit area.
    @ViewBuilder
    private func serviceRow(_ service: FullTextService) -> some View {
        Group {
            Toggle(isOn: Binding(
                get: { settings.setting(for: service).isEnabled },
                set: { settings.setService(service, enabled: $0) }
            )) {
                Text(service.displayName)
            }
            // A service with no valid URL has nothing to call, so the toggle
            // stays off and unavailable rather than pretending otherwise.
            .disabled(settings.setting(for: service).url == nil)
            .accessibilityIdentifier("settings.service.\(service.rawValue).enabled")

            // The address is the prompt, not the label — see `AccountView`.
            TextField("\(service.displayName) URL", text: Binding(
                get: { serviceDrafts[service] ?? settings.setting(for: service).urlString },
                set: { serviceDrafts[service] = $0 }
            ), prompt: Text(service.placeholder))
            .labelsHidden()
            #if os(iOS)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .onSubmit { commitDraft(service) }
            .accessibilityIdentifier("settings.service.\(service.rawValue).url")

            if let error = serviceErrors[service] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Typography.syncStatus)
                    .foregroundStyle(Palette.accent)
                    .accessibilityIdentifier("settings.service.\(service.rawValue).error")
            }

            // macOS gives a text field no return key on the way out of the form,
            // and iOS forms swallow `onSubmit` when the keyboard is dismissed by
            // a tap elsewhere. An explicit apply is the one path that works on
            // both, and it is only shown while there is something to apply.
            if hasPendingDraft(service) {
                Button("Apply") { commitDraft(service) }
                    .accessibilityIdentifier("settings.service.\(service.rawValue).apply")
            }

            if service == .fiveFilters {
                apiKeyRows
            }
        }
    }

    /// **Full-Text RSS only.** Mercury accepts no key, so offering a field for
    /// one would invite a secret to be typed where it can only be leaked.
    ///
    /// One control per row, per Chunk 7's finding. The field starts empty on
    /// every appearance and is cleared after a save: what's on screen is what
    /// the user is typing, never what is stored.
    @ViewBuilder
    private var apiKeyRows: some View {
        // A stored key shows as bullets rather than as prose. The bullets are the
        // prompt, so they are gone on the first keystroke and nothing was read
        // out of the Keychain to draw them — `hasStoredKey` only asks whether the
        // item exists. The run is a fixed length on purpose: sizing it to the key
        // would put the secret's length on screen.
        SecureField(
            "API key",
            text: $apiKeyDraft,
            prompt: Text(hasStoredKey ? "••••••••••" : "API key (optional)")
        )
            .labelsHidden()
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .onSubmit { saveAPIKey() }
            .accessibilityIdentifier("settings.service.fiveFilters.key")

        if let keyError {
            Label(keyError, systemImage: "exclamationmark.triangle")
                .font(Typography.syncStatus)
                .foregroundStyle(Palette.accent)
                .accessibilityIdentifier("settings.service.fiveFilters.keyError")
        }

        if let keyDestinationNote {
            Text(keyDestinationNote)
                .font(Typography.syncStatus)
                .foregroundStyle(Palette.secondaryText)
                .accessibilityIdentifier("settings.service.fiveFilters.keyHost")
        }

        if !apiKeyDraft.isEmpty {
            Button("Save Key") { saveAPIKey() }
                .accessibilityIdentifier("settings.service.fiveFilters.keySave")
        }

        if hasStoredKey {
            Button("Remove Key", role: .destructive) { saveAPIKey(clearing: true) }
                .accessibilityIdentifier("settings.service.fiveFilters.keyRemove")
        }
    }

    private func saveAPIKey(clearing: Bool = false) {
        do {
            // Pinned to the address configured right now. Saving a key is the
            // one moment the user has said where it belongs, so it is also the
            // only moment the app can record that without asking.
            try environment.serviceKeys.setKey(
                clearing ? nil : apiKeyDraft,
                for: .fiveFilters,
                host: ServiceKeyHost.of(settings.setting(for: .fiveFilters).url)
            )
            apiKeyDraft = ""
            keyError = nil
            reloadKeyState()
        } catch {
            keyError = error.localizedDescription
        }
    }

    private func reloadKeyState() {
        hasStoredKey = environment.serviceKeys.hasKey(for: .fiveFilters)
        keyHost = environment.serviceKeys.pinnedHost(for: .fiveFilters)
    }

    /// What the key row says underneath the field.
    ///
    /// The mismatch case is the one that has to be legible: the key is not sent
    /// to an address it wasn't saved for, so without this the user would see
    /// Full-Text RSS refuse the request and have no way to tell why.
    private var keyDestinationNote: String? {
        guard hasStoredKey else { return nil }
        guard let keyHost else {
            return "The stored key will be pinned to this address the first time it is used."
        }
        let configured = ServiceKeyHost.of(settings.setting(for: .fiveFilters).url)
        // origin-rule: only picks the sentence. `ServiceKeyStoring` decides where the key goes.
        guard configured != keyHost else { return "The stored key is sent only to \(keyHost)." }
        return "The stored key is pinned to \(keyHost) and will not be sent to this address. "
            + "Save it again to move it."
    }

    private func hasPendingDraft(_ service: FullTextService) -> Bool {
        guard let draft = serviceDrafts[service] else { return false }
        return draft.trimmingCharacters(in: .whitespacesAndNewlines)
            != settings.setting(for: service).urlString
    }

    private func commitDraft(_ service: FullTextService) {
        let draft = serviceDrafts[service] ?? settings.setting(for: service).urlString
        if let error = settings.setServiceURL(draft, for: service) {
            serviceErrors[service] = error
        } else {
            serviceErrors[service] = nil
            // Echo back what was actually stored, so the field shows the
            // https:// a bare host gained.
            serviceDrafts[service] = settings.setting(for: service).urlString
        }
    }

    private func loadDrafts() {
        for service in FullTextService.allCases where serviceDrafts[service] == nil {
            serviceDrafts[service] = settings.setting(for: service).urlString
        }
        wordsPerMinuteDraft = String(settings.wordsPerMinute)
        // Existence and destination only. The key itself is never fetched here.
        reloadKeyState()
    }

    // MARK: - AI

    private func aiSection(_ settings: Bindable<AppSettings>) -> some View {
        Section {
            if environment.offersPrivateCloud {
                Picker("Summarize With", selection: settings.summaryPreference) {
                    ForEach(SummaryPreference.allCases) { preference in
                        Text(preference.displayName).tag(preference)
                    }
                }
                .accessibilityIdentifier("settings.ai.preference")
            }

            TextEditor(text: settings.aiSystemPrompt)
                .frame(minHeight: 110)
                .font(Typography.syncStatus)
                .accessibilityIdentifier("settings.ai.prompt")

            Button("Reset to Default") {
                settings.wrappedValue.resetAISystemPrompt()
            }
            .disabled(settings.wrappedValue.isAISystemPromptDefault)
            .accessibilityIdentifier("settings.ai.reset")
        } header: {
            Text("Summaries")
        } footer: {
            Text("Instructions given to Apple Intelligence when summarizing an article. \(summaryLocation)")
        }
    }

    /// Where the article goes, for the choice that's in force (#76). Says what is
    /// sent and to whom, because this is where the reader agrees to it.
    private var summaryLocation: String {
        guard environment.offersPrivateCloud else { return "Summaries run on this device." }
        let sent = "Apple says it uses them only to write the summary and doesn't keep them. This setting applies to this device only."
        switch settings.summaryPreference {
        case .onDeviceOnly:
            return "Summaries run on this device, and articles aren't sent anywhere. Private Cloud Compute can summarize longer articles, but sends them to Apple's servers."
        case .cloudForLongArticles:
            return "Summaries run on this device. When an article is too long for that, its text and these instructions are sent to Apple's Private Cloud Compute servers. \(sent)"
        case .cloudFirst:
            return "The text of each article you summarize and these instructions are sent to Apple's Private Cloud Compute servers. \(sent) If they can't be reached or you've reached Apple's daily limit, this device writes the summary."
        }
    }

    // MARK: - iCloud

    /// Goes through the environment rather than binding the setting, because
    /// turning this on can involve the account as well as the settings.
    private var cloudSection: some View {
        Section {
            Toggle("Sync with iCloud", isOn: Binding(
                get: { settings.isCloudSyncEnabled },
                set: { enabled in
                    Task { await environment.setCloudSync(enabled: enabled) }
                }
            ))
            .disabled(!settings.isCloudSyncAvailable)
            .accessibilityIdentifier("settings.icloud.toggle")

            if let error = environment.cloudSyncError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Typography.syncStatus)
                    .foregroundStyle(Palette.accent)
                    .accessibilityIdentifier("settings.icloud.error")
            }
        } header: {
            Text("iCloud")
        } footer: {
            if settings.isCloudSyncAvailable {
                Text("Shares your account, service addresses and API keys, default full text source, summary instructions and reading speed with your other devices that have this on. Your account and API keys also need iCloud Keychain turned on. Fonts, themes, the progress indicator, where summaries are written and the cache stay separate on each device.")
            } else {
                Text("Sign in to iCloud on this device to use this.")
            }
        }
    }

    // MARK: - About

    /// Last section on purpose: it's the one thing here that's read rather than
    /// changed, and a build number is what a tester quotes in a report.
    ///
    /// Version and build are separate rows rather than one `1.0 (2)` line, so
    /// each can be read out on its own — the sidebar's corner is where the
    /// combined form belongs, because there is only room for one line there.
    private var aboutSection: some View {
        Section {
            LabeledContent("Version") {
                Text(AppVersion.short)
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityIdentifier("settings.about.version")
            }
            LabeledContent("Build") {
                Text(AppVersion.build)
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityIdentifier("settings.about.build")
            }
            Link("Help", destination: AppContact.help)
                .accessibilityIdentifier("settings.about.help")
            // The address stays on screen for anyone with no mail app set up,
            // for whom the link opens nothing useful.
            Link(destination: AppContact.feedbackURL()) {
                LabeledContent("Send Feedback", value: AppContact.email)
            }
            .accessibilityIdentifier("settings.about.feedback")
            // No products means no button: that's what keeps the tip jar
            // invisible until the products are live, offline, and in a storefront
            // that doesn't sell them.
            if !environment.tips.offers.isEmpty {
                Button("Support Pondscroll") { isShowingSupport = true }
                    .accessibilityIdentifier("settings.about.support")
            }
            Link("Website", destination: AppContact.website)
                .accessibilityIdentifier("settings.about.website")
            Link("Privacy Policy", destination: AppContact.privacyPolicy)
                .accessibilityIdentifier("settings.about.privacy")
            Button("Acknowledgements") { isShowingAcknowledgements = true }
                .accessibilityIdentifier("settings.about.acknowledgements")
        } header: {
            Text("About")
        }
    }
}

/// The iOS presentation: a sheet with its own navigation bar and a Done button.
///
/// macOS uses the `Settings` scene instead and needs neither, which is why the
/// chrome lives out here rather than in `SettingsView`.
struct SettingsSheet: View {

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SettingsView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("settings.done")
                    }
                }
        }
    }
}
