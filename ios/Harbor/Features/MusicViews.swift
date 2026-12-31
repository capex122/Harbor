import SwiftUI
import UniformTypeIdentifiers

struct MusicView: View {
    @State private var server = Subsonic.saved
    @State private var query = ""
    @State private var chart: [Track] = []
    @State private var found: [Track] = []
    @State private var albums: [Album] = []
    @State private var local: [Track] = []
    @State private var error: String?
    @State private var connecting = false
    @State private var importing = false
    @State private var shelf = MusicShelf.shared

    var body: some View {
        List {
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.accent).listRowBackground(Color.clear) }
            if !query.isEmpty { tracks("Results", found) } else {
                Section {
                    link("Liked songs", "heart.fill", shelf.likes.count, .likes)
                    link("Playlists", "music.note.list", shelf.lists.count, .lists)
                    link("Recently played", "clock", shelf.history.count, .history)
                }
                .listRowBackground(Theme.surface)
                if let server {
                    Section(header: SectionNote { Text("Newest on your server") }) {
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 12) {
                                ForEach(albums) { a in
                                    NavigationLink { AlbumView(server: server, album: a) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            RemoteImage(url: a.artwork, side: 130, placeholder: "music.note").frame(width: 130, height: 130).background(Theme.surface).clipShape(.rect(cornerRadius: Theme.radius(10)))
                                            Text(a.title).font(.caption.weight(.semibold)).lineLimit(1)
                                            Text(a.artist).font(.caption2).foregroundStyle(Theme.muted).lineLimit(1)
                                        }
                                        .frame(width: 130)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .scrollIndicators(.hidden).frame(height: 170)
                    }
                    .listRowBackground(Color.clear)
                }
                Section(header: SectionNote { Text("On this device") }) {
                    ForEach(Array(local.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { MusicPlayer.shared.play(local, at: i) } }
                    Button("Import audio files", systemImage: "square.and.arrow.down") { importing = true }
                }
                .listRowBackground(Theme.surface)
                tracks("Top tracks, 30-second previews", chart)
                Section {
                    if server == nil { Button("Connect a music server", systemImage: "server.rack") { connecting = true } }
                    else { Button("Disconnect server", role: .destructive) { Subsonic.save(nil); server = nil; albums = [] } }
                } footer: { SectionNote { Text("Full songs come from your own files or from a Subsonic-compatible server such as Navidrome.") } }
                    .listRowBackground(Theme.surface)
            }
        }
        .harborList()
        .navigationTitle("Music").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Songs and artists")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { _ = Files.importPicked(urls, into: "Music"); Task { local = await MusicPlayer.localTracks() } }
        }
        .sheet(isPresented: $connecting) {
            ServerForm(title: "Music server", placeholder: "http://192.168.1.20:4533", needsLogin: true) { base, user, pass in
                let s = Subsonic(base: base, user: user, password: pass)
                try await s.ping()
                Subsonic.save(s)
                server = s
            }
        }
        .task { local = await MusicPlayer.localTracks() }
        .task(id: server?.base) {
            do {
                error = nil
                if chart.isEmpty { chart = try await Deezer.chart() }
                if let server { albums = try await server.albums() }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .task(id: query) {
            guard query.count > 1 else { found = []; return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            async let mine = server?.search(query)
            async let previews = Deezer.search(query)
            let a = (try? await mine) ?? [], b = (try? await previews) ?? []
            if !Task.isCancelled { found = a + b }
        }
    }
    private func link(_ title: String, _ icon: String, _ count: Int, _ part: SongsView.Part) -> some View {
        NavigationLink { if part == .lists { PlaylistsView() } else { SongsView(part: part) } } label: {
            HStack { Label(title, systemImage: icon); Spacer(); Text("\(count)").monospacedDigit().foregroundStyle(Theme.muted) }.frame(minHeight: 34)
        }
    }
    private func tracks(_ title: String, _ list: [Track]) -> some View {
        Section(title) { ForEach(Array(list.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { MusicPlayer.shared.play(list, at: i) } } }
            .listRowBackground(Theme.surface)
    }
}

/// Liking a song and putting it into a playlist.
struct SongActions: View {
    var track: Track
    @State private var shelf = MusicShelf.shared
    var body: some View {
        let liked = shelf.isLiked(track.id)
        Button(liked ? "Remove from liked songs" : "Like", systemImage: liked ? "heart.slash" : "heart") { shelf.toggleLike(track) }
        Menu("Add to playlist", systemImage: "text.badge.plus") {
            ForEach(shelf.lists) { l in
                let has = l.tracks.contains { $0.id == track.id }
                Button { has ? shelf.remove([track.id], from: l) : shelf.add(track, to: l) } label: { Label(l.name, systemImage: has ? "checkmark" : "music.note.list") }
            }
            Divider()
            Button("New playlist", systemImage: "plus") { NameQuestion.shared.ask("New playlist", "") { shelf.create($0, with: track) } }
        }
    }
}

/// Liked songs, the last played ones, or a playlist.
struct SongsView: View {
    enum Part: Hashable { case likes, history, lists, list(String) }
    var part: Part
    @State private var shelf = MusicShelf.shared
    @Environment(\.dismiss) private var dismiss
    private var list: SongList? { if case .list(let id) = part { shelf.lists.first { $0.id == id } } else { nil } }
    private var songs: [Song] { part == .likes ? shelf.likes : part == .history ? shelf.history : list?.tracks ?? [] }
    var body: some View {
        let songs = songs, queue = songs.map(\.track)
        List {
            if !songs.isEmpty {
                HStack(spacing: 10) {
                    Button { MusicPlayer.shared.play(queue, at: 0) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(PillButton(kind: .main))
                    Button { MusicPlayer.shared.play(queue.shuffled(), at: 0) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(PillButton())
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            ForEach(Array(queue.enumerated()), id: \.element.id) { i, t in
                TrackRow(track: t) { MusicPlayer.shared.play(queue, at: i) }.listRowBackground(Theme.surface)
                    .deleteDisabled(part == .history).moveDisabled(list == nil)
            }
            .onDelete { at in
                let gone = at.map { queue[$0] }
                if let list { shelf.remove(Set(gone.map(\.id)), from: list) } else { gone.forEach { shelf.toggleLike($0) } }
            }
            .onMove { from, to in if let list { shelf.move(from, to, in: list) } }
        }
        .harborList()
        .overlay {
            if songs.isEmpty {
                Message(title: "No songs yet", icon: part == .likes ? "heart" : "music.note",
                        text: part == .likes ? "Hold a song and choose Like." : part == .history ? "Songs you play appear here." : "Hold a song and choose Add to playlist.")
            }
        }
        .navigationTitle(part == .likes ? "Liked songs" : part == .history ? "Recently played" : list?.name ?? "").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let list {
                Menu("Playlist", systemImage: "ellipsis.circle") {
                    Button("Rename", systemImage: "pencil") { NameQuestion.shared.ask("Rename playlist", list.name) { shelf.rename(list, $0) } }
                    Button("Delete playlist", systemImage: "trash", role: .destructive) { dismiss(); shelf.delete(list) }
                }
            }
        }
    }
}

private struct PlaylistsView: View {
    @State private var shelf = MusicShelf.shared
    var body: some View {
        List {
            ForEach(shelf.lists) { l in
                NavigationLink { SongsView(part: .list(l.id)) } label: {
                    HStack(spacing: 12) {
                        RemoteImage(url: l.tracks.first { $0.artwork?.isEmpty == false }?.track.artwork, side: 44, placeholder: "music.note.list").frame(width: 44, height: 44)
                            .background(Theme.elevated).clipShape(.rect(cornerRadius: Theme.radius(6)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.name).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(l.tracks.count == 1 ? "1 song" : "\(l.tracks.count) songs").font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .onDelete { at in at.map { shelf.lists[$0] }.forEach { shelf.delete($0) } }
        }
        .harborList()
        .overlay { if shelf.lists.isEmpty { Message(title: "No playlists yet", icon: "music.note.list", text: "Make one with the plus button.") } }
        .navigationTitle("Playlists").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("New playlist", systemImage: "plus") { NameQuestion.shared.ask("New playlist", "") { shelf.create($0) } } }
    }
}

private struct TrackRow: View {
    var track: Track
    var play: () -> Void
    @State private var music = MusicPlayer.shared
    @State private var shelf = MusicShelf.shared
    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                RemoteImage(url: track.artwork, side: 44, placeholder: "music.note").frame(width: 44, height: 44).background(Theme.elevated).clipShape(.rect(cornerRadius: Theme.radius(6)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(music.current?.id == track.id ? Theme.accent : Theme.ink)
                    Text(track.artist).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if shelf.isLiked(track.id) { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Theme.accent).accessibilityLabel("Liked") }
                if track.isPreview { Text("Preview").font(.caption2).foregroundStyle(Theme.muted) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { SongActions(track: track) }
    }
}

private struct AlbumView: View {
    var server: Subsonic
    var album: Album
    @State private var songs: [Track] = []
    @State private var error: String?
    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(Theme.accent) }
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { MusicPlayer.shared.play(songs, at: i) }.listRowBackground(Theme.surface) }
        }
        .harborList()
        .overlay { if songs.isEmpty, error == nil { ProgressView() } }
        .navigationTitle(album.title).navigationBarTitleDisplayMode(.inline)
        .task { do { songs = try await server.songs(album) } catch { self.error = error.localizedDescription } }
    }
}

struct MiniPlayer: View {
    @State private var music = MusicPlayer.shared
    @State private var open = false
    var body: some View {
        if let t = music.current {
            HStack(spacing: 12) {
                Button { open = true } label: {
                    HStack(spacing: 12) {
                        RemoteImage(url: t.artwork, side: 40, placeholder: "music.note").frame(width: 40, height: 40).clipShape(.rect(cornerRadius: Theme.radius(6)))
                        VStack(alignment: .leading) {
                            Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(music.error ?? t.artist).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Button(music.isPlaying ? "Pause" : "Play", systemImage: music.isPlaying ? "pause.fill" : "play.fill") { music.toggle() }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                Button("Stop", systemImage: "xmark") { music.stop() }.labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.elevated, in: .rect(cornerRadius: Theme.radius(14)))
            .padding(.horizontal, 8).padding(.bottom, 6)
            .sheet(isPresented: $open) { NowPlayingView() }
        }
    }
}

private struct NowPlayingView: View {
    @State private var music = MusicPlayer.shared
    @State private var dragging: Double?
    @State private var shelf = MusicShelf.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 26) {
            RemoteImage(url: music.current?.artwork, side: 320, placeholder: "music.note").frame(maxWidth: 320).aspectRatio(1, contentMode: .fit)
                .background(Theme.surface).clipShape(.rect(cornerRadius: Theme.radius(18)))
            VStack(spacing: 4) {
                Text(music.current?.title ?? "").font(.title3.bold()).lineLimit(2).multilineTextAlignment(.center)
                Text(music.current?.artist ?? "").foregroundStyle(Theme.muted)
                if music.current?.isPreview == true { Text("30-second preview").font(.caption).foregroundStyle(Theme.muted) }
            }
            // One redraw a second, and only while this sheet is open and something plays.
            TimelineView(.animation(minimumInterval: 1, paused: !music.isPlaying)) { _ in
                let length = max(music.duration, 1), now = dragging ?? music.time
                VStack {
                    Slider(value: .init(get: { min(now, length) }, set: { dragging = $0 }), in: 0...length) { editing in
                        if !editing, let d = dragging { music.seek(d); dragging = nil }
                    }
                    .accessibilityLabel("Position")
                    HStack { Text(clock(now)); Spacer(); Text(clock(length)) }.font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            HStack(spacing: 44) {
                Button("Previous", systemImage: "backward.fill") { music.previous() }
                Button(music.isPlaying ? "Pause" : "Play", systemImage: music.isPlaying ? "pause.fill" : "play.fill") { music.toggle() }.font(.system(size: 44))
                Button("Next", systemImage: "forward.fill") { music.next() }.disabled(music.index + 1 >= music.queue.count)
            }
            .labelStyle(.iconOnly).font(.title).foregroundStyle(Theme.ink)
            if let t = music.current {
                HStack(spacing: 44) {
                    let liked = shelf.isLiked(t.id)
                    Button(liked ? "Remove from liked songs" : "Like", systemImage: liked ? "heart.fill" : "heart") { shelf.toggleLike(t) }
                        .labelStyle(.iconOnly).foregroundStyle(liked ? Theme.accent : Theme.ink).frame(width: 44, height: 44)
                    Menu { SongActions(track: t) } label: { Image(systemName: "text.badge.plus").frame(width: 44, height: 44) }.accessibilityLabel("Add to playlist")
                }
                .font(.title3)
            }
            if let e = music.error { Text(e).font(.footnote).foregroundStyle(Theme.accent).multilineTextAlignment(.center) }
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).backdrop()
        .presentationDragIndicator(.visible).asksNames()
        .onChange(of: music.current == nil) { _, gone in if gone { dismiss() } }
    }
    private func clock(_ s: Double) -> String { let t = Int(max(0, s)); return String(format: "%d:%02d", t / 60, t % 60) }
}
