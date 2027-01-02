import SwiftUI

struct SettingsView: View {
    @State private var s = AppSettings.shared
    @State private var account = StremioAccount.shared
    @State private var signingIn = false
    @State private var cleared = false
    @State private var syncError: String?

    var body: some View {
        Form {
            Group {
                HarborAccountSection()
                Section(header: SectionNote { Text("Stremio account") }) {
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
                } header: { SectionNote { Text("Playback") } } footer: { SectionNote {
                    Text("Lower quality downloads less and saves battery. Low Power Mode always uses the battery saver.")
                } }
                Section(header: SectionNote { Text("Languages") }) {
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
                DebridSection()
                Section {
                    TextField("http://192.168.1.20:11470", text: $s.streamingServer).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { SectionNote { Text("Streaming server") } } footer: { SectionNote {
                    Text("Optional. The address of a Stremio-compatible server on your network. Without a debrid service it is needed for torrent sources, because this app does not download torrents itself.")
                } }
                KeysSection()
                Section(header: SectionNote { Text("App") }) {
                    NavigationLink(value: Route.themes) { LabeledContent("Theme", value: Theme.look.name) }
                    if Theme.look.id == Look.harbor.id { Toggle("Pure black background", isOn: $s.trueBlack) }
                    Button(cleared ? "Cache cleared" : "Clear cache") {
                        Task { await ResponseCache.shared.clear(); ImageStore.shared.clear(); cleared = true }
                    }
                    .disabled(cleared)
                    NavigationLink("Licenses") { LicensesView() }
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .listRowBackground(Theme.surface)
        }
        .harborList()
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $signingIn) { SignInView() }
    }
    private var languages: some View { ForEach(Lang.common.sorted { Lang.name($0) < Lang.name($1) }, id: \.self) { Text(Lang.name($0)).tag($0) } }
}

private struct HarborAccountSection: View {
    @State private var account = HarborAccount.shared
    @State private var sync = HarborSync.shared
    @State private var gate = ProfileGate.shared
    @State private var signingIn = false
    var body: some View {
        Section {
            if account.isSignedIn {
                LabeledContent("Signed in", value: account.username ?? "")
                if let p = sync.profile {
                    Button { gate.open() } label: {
                        HStack(spacing: 12) {
                            ProfileFace(name: p.name, avatar: p.avatar, color: p.color, size: 34)
                            Text(p.name).foregroundStyle(Theme.ink)
                            Spacer()
                            Text("Switch or edit profiles").font(.subheadline)
                        }
                    }
                    Picker("Ask who is watching", selection: $gate.ask) { ForEach(ProfileGate.Ask.allCases, id: \.self) { Text($0.title).tag($0) } }
                }
                Button(sync.isSyncing ? "Syncing" : "Sync now") { Task { await sync.sync(force: true) } }.disabled(sync.isSyncing)
                if let e = sync.error { Text(e).font(.footnote).foregroundStyle(Theme.accent) }
                else if let t = sync.lastSync { Text("Last synced \(t.formatted(.relative(presentation: .named)))").font(.footnote).foregroundStyle(Theme.muted) }
                ForEach(sync.missing, id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.muted) }
                Button("Sign out", role: .destructive) { account.signOut() }
            } else {
                Button("Sign in") { signingIn = true }
            }
        } header: { SectionNote { Text("Harbor account") } } footer: { SectionNote {
            if !account.isSignedIn {
                Text("Syncs with Harbor on your computer: your profiles, watchlist, watching progress and watched marks, manga and book progress, favorites, bookmarks, lists, highlights and sources, liked songs and playlists, and your rating keys.")
            }
        } }
        .sheet(isPresented: $signingIn) { HarborSignInView() }
    }
}

private struct HarborSignInView: View {
    @State private var name = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField("User name", text: $name).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
                if let error { Text(error).foregroundStyle(Theme.accent) }
                Section { } footer: { SectionNote { Text("Use the account you have in Harbor on your computer. Your password goes only to harborcommunity.site and is not kept on the phone.") } }
            }
            .navigationTitle("Harbor").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Signing in" : "Sign in") {
                        busy = true
                        error = nil
                        Task {
                            do {
                                try await HarborAccount.shared.signIn(username: name.trimmingCharacters(in: .whitespaces), password: password)
                                dismiss()
                                await HarborSync.shared.sync(force: true)
                                if HarborSync.shared.profiles.count > 1 { ProfileGate.shared.open() }
                            } catch { self.error = error.localizedDescription }
                            busy = false
                        }
                    }
                    .disabled(busy || name.isEmpty || password.isEmpty)
                }
            }
        }
    }
}

/// Accounts that turn torrent sources into links, which is where most 4K and 1080p sources come from.
private struct DebridSection: View {
    @State private var keys = Dictionary(uniqueKeysWithValues: Debrid.Service.allCases.map { ($0, $0.key) })
    @State private var results: [Debrid.Service: String] = [:]
    @State private var checking = false
    var body: some View {
        Section {
            ForEach(Debrid.Service.allCases) { s in
                VStack(alignment: .leading, spacing: 4) {
                    SecureField("\(s.title) key", text: .init(get: { keys[s] ?? "" }, set: { keys[s] = $0; s.key = $0; results[s] = nil }))
                        .textContentType(.none).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let r = results[s] { Text("\(s.title): \(r)").font(.footnote).foregroundStyle(Theme.muted) }
                }
            }
            if !Debrid.mine.isEmpty || keys.values.contains(where: { !$0.isEmpty }) {
                Button(checking ? "Checking" : "Check keys") {
                    checking = true
                    Task {
                        for d in Debrid.mine { do { results[d.service] = try await d.account() } catch { results[d.service] = error.localizedDescription } }
                        checking = false
                    }
                }
                .disabled(checking)
            }
        } header: { SectionNote { Text("Debrid services") } } footer: { SectionNote {
            Text("Most 4K and 1080p sources need this. Enter the same key as in Harbor on your computer, which does not pass it on to other devices. It stays on this phone and goes only to that service.")
        } }
    }
}

/// Optional keys for more scores, photos and money figures on title pages.
private struct KeysSection: View {
    @State private var sync = HarborSync.shared
    @State private var keys: [ServiceKey: String] = [:]
    var body: some View {
        Section {
            ForEach(ServiceKey.allCases) { k in
                SecureField("\(k.title) key", text: .init(get: { keys[k] ?? "" }, set: { keys[k] = $0; k.value = $0 }))
                    .textContentType(.none).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        } header: { SectionNote { Text("More ratings") } } footer: { SectionNote {
            Text("Optional. With your own free keys, title pages also show Rotten Tomatoes, Metacritic and other scores, cast photos for films, budgets and where a title streams.")
        } }
        .task(id: sync.lastSync) { for k in ServiceKey.allCases { keys[k] = k.value } }
    }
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
                Section { } footer: { SectionNote { Text("Your password goes only to Stremio. Harbor keeps the session in the phone's keychain.") } }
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
            item("Harbor community, TheTVDB, IMDb and Wikidata", "Ratings, cast, facts and awards on title pages.", "https://harborcommunity.site")
            item("TMDB", "This product uses the TMDB API but is not endorsed or certified by TMDB. Used only with your own key.", "https://www.themoviedb.org")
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
