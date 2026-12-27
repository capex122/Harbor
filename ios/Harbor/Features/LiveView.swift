import SwiftUI

struct LiveView: View {
    @State private var live = LiveStore.shared
    @State private var group = "All"
    @State private var query = ""
    @State private var shown: [Channel] = []
    @State private var adding = false

    var body: some View {
        List {
            if live.playlists.isEmpty {
                VStack(spacing: 16) {
                    Message(title: "Add your TV", icon: "antenna.radiowaves.left.and.right",
                            text: "Use an M3U playlist link or an Xtream login from your TV provider. Harbor comes without channels.")
                    Button("Add playlist") { adding = true }.buttonStyle(PrimaryButton()).frame(maxWidth: 260)
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let e = live.error { Label(e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.accent).listRowBackground(Color.clear) }
            ForEach(shown) { c in row(c) }
            if live.isLoading, shown.isEmpty { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .listStyle(.plain)
        .harborList()
        .navigationTitle("Live TV").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Channels")
        .toolbar {
            if !live.groups.isEmpty {
                Menu {
                    Picker("Group", selection: $group) {
                        Text("All").tag("All")
                        Text("Favorites").tag("★")
                        ForEach(live.groups.prefix(300), id: \.self) { Text($0).tag($0) }
                    }
                } label: { Label(group == "★" ? "Favorites" : group, systemImage: "line.3.horizontal.decrease.circle") }
            }
            Menu {
                Button("Add playlist", systemImage: "plus") { adding = true }
                if !live.playlists.isEmpty {
                    Button("Load TV guide", systemImage: "calendar") { Task { await live.loadGuide() } }
                    Button("Refresh channels", systemImage: "arrow.clockwise") { Task { await live.reload(force: true) } }
                    Menu("Remove playlist") {
                        ForEach(live.playlists) { p in Button(p.name, role: .destructive) { live.remove(p) } }
                    }
                }
            } label: { Label("Playlists", systemImage: "ellipsis.circle") }
        }
        .refreshable { await live.reload(force: true) }
        .sheet(isPresented: $adding) { AddPlaylistView() }
        .task { await live.start() }
        .task(id: Filter(query: query, group: group, count: live.channels.count, favorites: live.favorites.count)) { await filter() }
    }
    private struct Filter: Equatable { var query: String, group: String, count: Int, favorites: Int }

    /// Playlists can hold 50,000 channels, so filtering happens away from the main thread.
    private func filter() async {
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        let q = query.trimmingCharacters(in: .whitespaces), g = group
        if g == "★" {
            shown = live.channels.filter { live.isFavorite($0) && (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)) }
            return
        }
        let all = live.channels
        let r = await Task.detached {
            all.filter { (g == "All" || $0.group == g) && (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)) }
        }.value
        if !Task.isCancelled { shown = r }
    }

    private func row(_ c: Channel) -> some View {
        Button { play(c) } label: {
            HStack(spacing: 12) {
                RemoteImage(c.logo, side: 56, mode: .fit, placeholder: "tv").frame(width: 56, height: 40).padding(4)
                    .background(Theme.elevated, in: .rect(cornerRadius: Theme.radius(8)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let p = live.now(c) {
                        Text(p.title).font(.caption).lineLimit(1)
                        ProgressLine(value: Date().timeIntervalSince(p.start) / max(1, p.end.timeIntervalSince(p.start)))
                    } else { Text(c.group).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if live.isFavorite(c) { Image(systemName: "star.fill").foregroundStyle(Theme.accent).accessibilityLabel("Favorite") }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .swipeActions { favorite(c).tint(Theme.accent) }
        .contextMenu { favorite(c) }
    }
    private func favorite(_ c: Channel) -> some View {
        Button(live.isFavorite(c) ? "Remove favorite" : "Favorite", systemImage: live.isFavorite(c) ? "star.slash" : "star") { live.toggleFavorite(c) }
    }
    private func play(_ c: Channel) {
        guard let u = URL(string: c.url) else { live.error = "\(c.name) has a broken link."; return }
        PlayerController.shared.play(PlayRequest(title: c.name, subtitle: live.now(c)?.title ?? c.group, artwork: c.logo, url: u,
                                                 headers: c.headers, isLive: true))
    }
}

private struct AddPlaylistView: View {
    @State private var kind = Playlist.Kind.m3u
    @State private var name = ""
    @State private var url = ""
    @State private var user = ""
    @State private var password = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $kind) {
                    Text("M3U link").tag(Playlist.Kind.m3u)
                    Text("Xtream login").tag(Playlist.Kind.xtream)
                }
                .pickerStyle(.segmented)
                TextField("Name (optional)", text: $name)
                TextField(kind == .m3u ? "Playlist link" : "Server address", text: $url).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if kind == .xtream {
                    TextField("Username", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password)
                }
            }
            .navigationTitle("Add playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        Task { await LiveStore.shared.add(name: name, kind: kind, url: url, username: user, password: password) }
                        dismiss()
                    }
                    .disabled(url.isEmpty || (kind == .xtream && (user.isEmpty || password.isEmpty)))
                }
            }
        }
    }
}
