import SwiftUI

struct SettingsView: View {
    @State private var s = AppSettings.shared
    @State private var account = StremioAccount.shared
    @State private var signingIn = false
    @State private var cleared = false
    @State private var syncError: String?

    var body: some View {
        Form {
            Section("Stremio account") {
                if account.isSignedIn {
                    LabeledContent("Signed in", value: account.email ?? "")
                    Button(account.isSyncing ? "Syncing" : "Sync now") {
                        Task { do { syncError = nil; try await account.sync(force: true) } catch { syncError = error.localizedDescription } }
                    }
                    .disabled(account.isSyncing)
                    if let syncError { Text(syncError).font(.footnote).foregroundStyle(Theme.accent) }
                    Button("Sign out", role: .destructive) { account.signOut() }
                } else {
                    Button("Sign in") { signingIn = true }
                    Text("Optional. Brings your addons, library and progress to this device.").font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            Section {
                Picker("Picture", selection: $s.quality) { ForEach(Quality.allCases) { Text($0.title).tag($0) } }
                Toggle("Play next episode automatically", isOn: $s.autoplayNext)
                Toggle("Skip intros automatically", isOn: $s.autoSkipIntro)
                Toggle("Keep playing sound in the background", isOn: $s.backgroundAudio)
            } header: { Text("Playback") } footer: {
                Text("Lower quality downloads less and saves battery. Low Power Mode always uses the battery saver.")
            }
            Section("Languages") {
                Picker("Audio", selection: $s.audioLanguage) {
                    Text("Original").tag("")
                    languages
                }
                Toggle("Show subtitles", isOn: $s.subtitlesOn)
                Picker("Subtitles", selection: $s.subtitleLanguage) {
                    if !Lang.common.contains(s.subtitleLanguage) { Text(Lang.name(s.subtitleLanguage)).tag(s.subtitleLanguage) }
                    languages
                }
                LabeledContent("Subtitle size") { Slider(value: $s.subtitleSize, in: 14...38, step: 1).accessibilityLabel("Subtitle size") }
            }
            Section {
                TextField("http://192.168.1.20:11470", text: $s.streamingServer).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Streaming server") } footer: {
                Text("Optional. The address of a Stremio-compatible server on your network. It is needed only for torrent sources, because this app does not download torrents itself.")
            }
            Section("App") {
                Toggle("Pure black background", isOn: $s.trueBlack)
                Button(cleared ? "Cache cleared" : "Clear cache") {
                    Task { await ResponseCache.shared.clear(); ImageStore.shared.clear(); cleared = true }
                }
                .disabled(cleared)
                NavigationLink("Licenses") { LicensesView() }
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            }
        }
        .harborList()
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $signingIn) { SignInView() }
    }
    private var languages: some View { ForEach(Lang.common.sorted { Lang.name($0) < Lang.name($1) }, id: \.self) { Text(Lang.name($0)).tag($0) } }
}

private struct SignInView: View {
    @State private var email = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField("Email", text: $email).textContentType(.username).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
                if let error { Text(error).foregroundStyle(Theme.accent) }
                Section { } footer: { Text("Your password goes only to Stremio. Harbor keeps the session in the phone's keychain.") }
            }
            .navigationTitle("Stremio").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Signing in" : "Sign in") {
                        busy = true
                        error = nil
                        Task {
                            do { try await StremioAccount.shared.signIn(email: email, password: password); dismiss() }
                            catch {
                                // Signed in, but the first sync failed: the next one will catch up.
                                if StremioAccount.shared.isSignedIn { dismiss() } else { self.error = error.localizedDescription }
                            }
                            busy = false
                        }
                    }
                    .disabled(busy || email.isEmpty || password.isEmpty)
                }
            }
        }
    }
}

private struct LicensesView: View {
    var body: some View {
        List {
            item("Harbor", "This app is a native iOS version of Harbor.", "https://github.com/capex122/Harbor")
            item("AetherEngine", "Video engine. LGPL 3.0 with an App Store exception.", "https://github.com/superuser404notfound/AetherEngine")
            item("FFmpeg", "Media container support, used through AetherEngine. LGPL.", "https://ffmpeg.org")
            item("Stremio addon protocol", "Catalogs, information and sources.", "https://github.com/Stremio/stremio-addon-sdk")
            item("Project Gutenberg and Gutendex", "Public domain books.", "https://gutendex.com")
            item("Deezer", "Music charts and 30-second previews.", "https://www.deezer.com")
        }
        .harborList()
        .navigationTitle("Licenses").navigationBarTitleDisplayMode(.inline)
    }
    private func item(_ name: String, _ text: String, _ link: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(Theme.muted)
            if let u = URL(string: link) { Link(link, destination: u).font(.caption) }
        }
        .listRowBackground(Theme.surface)
    }
}
