import SwiftUI

struct DetailView: View {
    var preview: Meta
    @State private var full: Meta?
    @State private var isLoading = true
    @State private var season: Int?
    @State private var target: Target?
    @State private var expanded = false
    @State private var library = Library.shared
    @Environment(\.horizontalSizeClass) private var sizeClass
    struct Target: Identifiable { var meta: Meta; var video: Video; var id: String { video.id } }

    private var meta: Meta { full ?? preview }
    private var entry: LibraryEntry? { library.entries[meta.id] }
    private var hasEpisodes: Bool { meta.isSeries && !(meta.videos ?? []).isEmpty }

    /// What the big button plays: where the user stopped, or the first episode that is out.
    private var nextUp: Video? {
        if !hasEpisodes {
            if meta.isSeries { return nil }
            return meta.videos?.first ?? Video(id: meta.defaultVideoId ?? meta.id, title: meta.name)
        }
        let all = meta.orderedVideos
        if let id = entry?.videoId, let v = all.first(where: { $0.id == id }) {
            if entry?.watched.contains(id) == true { return meta.nextVideo(after: id) ?? v }
            return v
        }
        return all.first { $0.isOut } ?? all.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                VStack(alignment: .leading, spacing: 18) {
                    actions
                    if let d = meta.description {
                        Text(d).foregroundStyle(Theme.ink.opacity(0.85)).lineLimit(expanded ? nil : 4)
                            .onTapGesture { expanded.toggle() }
                    }
                    if let cast = meta.cast, !cast.isEmpty {
                        Text("Cast: ").foregroundStyle(Theme.muted) + Text(cast.prefix(6).joined(separator: ", "))
                    }
                    if hasEpisodes { episodes }
                }
                .font(.subheadline)
                .padding(.horizontal)
            }
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 30)
        }
        .background(Theme.canvas)
        .navigationTitle(meta.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $target) { SourcesView(meta: $0.meta, video: $0.video) }
        .task(id: preview.id) {
            full = await AddonClient.meta(AddonStore.shared.enabled, type: preview.type, id: preview.id)
            isLoading = false
            season = nextUp?.season ?? meta.orderedVideos.first?.season
        }
    }

    private var header: some View {
        RemoteImage(meta.background ?? meta.poster, side: Sizes.banner(sizeClass), placeholder: "").bannerHeight(0.36)
            .overlay { LinearGradient(colors: [.clear, Theme.canvas], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(meta.name).font(.title3.bold()).lineLimit(3)
                    FactsLine(meta: meta)
                }
                .padding(.horizontal)
            }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if let v = nextUp {
                Button { target = Target(meta: meta, video: v) } label: { Label(playTitle(v), systemImage: "play.fill") }
                    .buttonStyle(PrimaryButton())
                if let p = entry?.progress[v.id], !p.isFinished, p.position > 10 { ProgressLine(value: p.fraction) }
            } else if isLoading { ProgressView().frame(maxWidth: .infinity, minHeight: 50) }
            else { Text("No episodes are listed for this title yet.").foregroundStyle(Theme.muted) }
            HStack {
                action(library.isSaved(meta.id) ? "In library" : "Add to library", library.isSaved(meta.id) ? "bookmark.fill" : "bookmark") {
                    library.toggleSaved(meta)
                }
                if !hasEpisodes, let v = nextUp {
                    let seen = entry?.watched.contains(v.id) == true
                    action(seen ? "Watched" : "Mark watched", seen ? "checkmark.circle.fill" : "checkmark.circle") { library.setWatched(meta, v, !seen) }
                }
                if meta.id.hasPrefix("tt"), let u = URL(string: "https://www.imdb.com/title/\(meta.id)/") {
                    ShareLink(item: u) { Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44) }
                }
            }
            .font(.subheadline)
        }
    }
    private func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: icon).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 44) }
    }
    private func playTitle(_ v: Video) -> String {
        let resume = library.resumePosition(meta.id, videoId: v.id) != nil
        return [resume ? "Resume" : "Play", hasEpisodes ? v.code : nil].compactMap { $0 }.joined(separator: " ")
    }

    private var episodes: some View {
        let all = meta.orderedVideos
        let seasons = Array(Set(all.compactMap(\.season))).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
        let shown = seasons.count > 1 ? all.filter { $0.season == season } : all
        return LazyVStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Episodes").font(.headline)
                Spacer()
                if seasons.count > 1 {
                    Picker("Season", selection: $season) {
                        ForEach(seasons, id: \.self) { Text($0 == 0 ? "Specials" : "Season \($0)").tag(Int?.some($0)) }
                    }
                }
            }
            ForEach(shown) { v in episode(v) }
        }
    }

    private func episode(_ v: Video) -> some View {
        let seen = entry?.watched.contains(v.id) == true
        return Button { target = Target(meta: meta, video: v) } label: {
            HStack(alignment: .top, spacing: 12) {
                RemoteImage(v.thumbnail ?? meta.background, side: 130).frame(width: 130, height: 74).background(Theme.surface)
                    .overlay(alignment: .bottom) {
                        if let p = entry?.progress[v.id], !p.isFinished { ProgressLine(value: p.fraction).padding(5) }
                    }
                    .clipShape(.rect(cornerRadius: 8))
                    .opacity(seen ? 0.5 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text([v.episode.map(String.init), v.title].compactMap { $0 }.joined(separator: ". ")).font(.subheadline.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        if seen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).accessibilityLabel("Watched") }
                        if let d = v.released { Text(v.isOut ? d.formatted(date: .abbreviated, time: .omitted) : "Airs \(d.formatted(date: .abbreviated, time: .omitted))") }
                    }
                    .font(.caption).foregroundStyle(Theme.muted)
                    if let o = v.overview { Text(o).font(.caption).foregroundStyle(Theme.muted).lineLimit(2) }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(seen ? "Mark as not watched" : "Mark as watched", systemImage: seen ? "circle" : "checkmark.circle") { library.setWatched(meta, v, !seen) }
        }
    }
}

struct SourcesView: View {
    var meta: Meta
    var video: Video
    @State private var finder = SourceFinder()
    @State private var pick: RankedStream?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                ForEach(finder.ranked) { s in
                    Button { choose(s) } label: { SourceRow(source: s, isBest: s.id == finder.ranked.first?.id) }
                        .listRowBackground(Theme.surface)
                }
                if finder.isSearching {
                    HStack { ProgressView(); Text("Asking your addons").foregroundStyle(Theme.muted) }.listRowBackground(Color.clear)
                }
                if finder.torrentOnly > 0 {
                    Text("\(finder.torrentOnly) torrent-only sources are hidden. They need a streaming server, which you can set in Settings.")
                        .font(.footnote).foregroundStyle(Theme.muted).listRowBackground(Color.clear)
                }
                if finder.hasSearched, finder.ranked.isEmpty, finder.torrentOnly == 0 { empty.listRowBackground(Color.clear) }
            }
            .harborList()
            .navigationTitle([video.id == meta.id ? nil : video.code, video.title].compactMap { $0 }.joined(separator: " · "))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .task { await finder.search(meta, videoId: video.id) }
        // The player opens once this sheet is gone; iOS cannot show both at the same time.
        .onDisappear {
            if let pick, let r = PlayRequest.make(pick, meta: meta, video: video, alternatives: finder.ranked) { PlayerController.shared.play(r) }
        }
    }

    private var empty: some View {
        let any = AddonStore.shared.enabled.contains { $0.offers("stream") }
        return Message(title: any ? "No sources found" : "No source addon yet", icon: "play.slash",
                       text: any ? "None of your addons has this title."
                           : "Harbor comes without sources. Add your own addons under More, Addons, or sign in to Stremio in Settings to bring yours along.")
    }

    private func choose(_ s: RankedStream) {
        if SourceFinder.playURL(s.item) != nil { pick = s; dismiss(); return }
        let link = s.item.externalUrl ?? s.item.ytId.map { "https://www.youtube.com/watch?v=\($0)" }
        if let link, let u = URL(string: link) { openURL(u) }
    }
}

private struct SourceRow: View {
    var source: RankedStream
    var isBest: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if isBest { tag("Best match", filled: true) }
                ForEach(source.info.badges, id: \.self) { tag($0, filled: false) }
                Spacer(minLength: 0)
            }
            Text(source.item.filename ?? source.item.title ?? source.item.name ?? "Source").font(.subheadline).lineLimit(2)
            HStack(spacing: 8) {
                Text(source.item.addonName)
                if let b = source.info.size { Text(b.formatted(.byteCount(style: .file))) }
                if SourceFinder.playURL(source.item) == nil { Label("Opens outside Harbor", systemImage: "arrow.up.right") }
            }
            .font(.caption).foregroundStyle(Theme.muted)
        }
        .foregroundStyle(Theme.ink)
    }
    private func tag(_ s: String, filled: Bool) -> some View {
        Text(s).font(.caption2.bold()).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(filled ? .black : Theme.ink).background(filled ? Theme.accent : Theme.elevated, in: .rect(cornerRadius: 5))
    }
}
