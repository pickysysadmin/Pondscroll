//
//  AccountView.swift
//  Pondscroll
//

import SwiftUI

/// Account entry: FreshRSS URL, username, API password.
///
/// **This is Chunk 7's account section, brought forward.** Chunk 4 is the first
/// chunk that runs the app for real, and without somewhere to type credentials
/// there is no way to point it at the dev instance at all — the Keychain is
/// empty on a fresh install and nothing else in the app can write to it. Chunk 7
/// keeps this section and adds appearance, cache, services, AI and iCloud
/// around it.
///
/// The password is the FreshRSS **API password**, not the web login. FreshRSS
/// keeps them separate and only the API one satisfies `ClientLogin`.
struct AccountView: View {

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var isValidating = false

    private var canSubmit: Bool {
        !isValidating
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Hint text goes in `prompt:`, never in the label. A label is
                    // drawn in `Form`'s leading column on macOS and folded into the
                    // placeholder on iOS, which is how the same code came out as
                    // grey placeholder on one platform and a black field name on
                    // the other. `labelsHidden()` keeps the name for VoiceOver.
                    TextField("Server address", text: $address, prompt: Text("rss.example.com"))
                        .labelsHidden()
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("account.address")

                    TextField("Username", text: $username, prompt: Text("Username (Case-sensitive)"))
                        .labelsHidden()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("account.username")

                    SecureField("API password", text: $password, prompt: Text("API password"))
                        .labelsHidden()
                        .accessibilityIdentifier("account.password")
                } header: {
                    Text("FreshRSS")
                } footer: {
                    Text("The password is the API password from FreshRSS's profile page, not your web login. TLS is required.")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Palette.accent)
                            .accessibilityIdentifier("account.error")
                    }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            Text(isValidating ? "Signing in…" : "Sign In")
                            if isValidating {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("account.submit")
                }

                // The only way a new device can reach this toggle: this sheet
                // can't be dismissed until there is an account, so Settings is
                // out of reach.
                if environment.needsAccount, environment.settings.isCloudSyncAvailable {
                    Section {
                        Toggle("Sync with iCloud", isOn: Binding(
                            get: { environment.settings.isCloudSyncEnabled },
                            set: { enabled in
                                Task { await environment.setCloudSync(enabled: enabled) }
                            }
                        ))
                        .accessibilityIdentifier("account.icloud.toggle")
                    } footer: {
                        if environment.settings.isCloudSyncEnabled {
                            Text("Waiting for your account from iCloud. This can take a minute, and needs iCloud Keychain turned on. You can also sign in above.")
                        } else {
                            Text("Already signed in on another device? Turn this on to bring your account and settings here.")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Account")
            .accessibilityIdentifier("account.root")
            .toolbar {
                // No way out until an account exists — there is nothing behind
                // this sheet to go back to.
                if !environment.needsAccount {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("account.done")
                    }
                }
                // Issue #110. With no account the sheet can't be dismissed and
                // it disables the window's close button, so someone who
                // installed Pondscroll before having their FreshRSS details to
                // hand was left with Force Quit. iOS gets no equivalent: apps
                // there don't quit themselves, and leaving is a swipe home.
                #if os(macOS)
                if environment.needsAccount {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Quit Pondscroll") { NSApplication.shared.terminate(nil) }
                            .accessibilityIdentifier("account.quit")
                    }
                }
                #endif
            }
        }
        .interactiveDismissDisabled(environment.needsAccount)
        #if os(macOS)
        // Issue #124. A fixed size, not a minimum. With only a minimum the
        // sheet's window follows its content, and removing the account changes
        // that content (the Quit button, the emptied fields) while the sheet
        // is being laid out; SwiftUI then resizes the window from inside its
        // own layout pass, which AppKit logs as "It's not legal to call
        // -layoutSubtreeIfNeeded on a view which is already being laid out."
        // The form scrolls, so nothing is cut off.
        .frame(width: 460, height: 420)
        #endif
        .onAppear(perform: prefill)
        // Nothing announces a Keychain item arriving from iCloud, so while this
        // sheet is waiting for one it has to keep looking.
        .task(id: environment.settings.isCloudSyncEnabled) {
            guard environment.settings.isCloudSyncEnabled else { return }
            while environment.needsAccount, !Task.isCancelled {
                await environment.reconcileCloudAccount()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        // An account from iCloud arrives without `submit` running. During a
        // typed sign-in, `submit` does the dismissing.
        .onChange(of: environment.needsAccount) { _, needsAccount in
            if !needsAccount, !isValidating { dismiss() }
        }
    }

    /// Fills in the server and username of the account already signed in, so
    /// changing a password isn't a retype of everything. The password itself is
    /// never read back out — it's in the Keychain and this field is for a new
    /// one.
    private func prefill() {
        guard let credentials = environment.credentials, address.isEmpty else { return }
        address = credentials.serverURL.absoluteString
        username = credentials.username
    }

    private func submit() async {
        isValidating = true
        errorMessage = nil
        // A real login round trip before anything is saved — an account that
        // doesn't work is worse than none, because none is what prompts for one.
        let failure = await environment.signIn(
            address: address,
            username: username,
            password: password
        )
        isValidating = false

        if let failure {
            errorMessage = failure
        } else {
            password = ""
            dismiss()
        }
    }
}
