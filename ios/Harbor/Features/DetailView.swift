import SwiftUI

struct DetailView: View {
    var preview: Meta
    @State private var full: Meta?
    @State private var isLoading = true
    @State private var season: Int?
    @State private var target: Target?
    @State private var expanded = false
    @State private var facts = TitleFacts()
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
                    FactsHeader(facts: facts)
                    if hasEpisodes { episodes }
                    FactsSections(facts: facts, cast: meta.cast ?? [])
                }
                .font(.subheadline)
                .padding(.horizontal)
            }
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 30)
        }
        #if DEBUG
        // scripts/photos.sh photographs both ends of the page.
        .defaultScrollAnchor(ProcessInfo.processInfo.environment["HARBOR_SCROLL"] == "end" ? .bottom : nil)
        #endif
        .backdrop()
        .navigationTitle(meta.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $target) { SourcesView(meta: $0.meta, video: $0.video) }
        .task(id: preview.id) {
            full = await AddonClient.meta(AddonStore.shared.enabled, type: preview.type, id: preview.id)
            isLoading = false
            season = nextUp?.season ?? meta.orderedVideos.first?.season
        }
        .task(id: preview.id) { await TitleFactsLoader.load(preview.id, type: preview.isSeries ? "series" : "movie") { facts = $0 } }
    }

    private var header: some View {
        RemoteImage(meta.background ?? meta.poster, side: Sizes.banner(sizeClass), placeholder: "").bannerHeight(0.36)
            .fadesOut()
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(meta.name).font(.system(.title3, design: Theme.look.id == Look.harbor.id ? .default : Theme.look.heading).bold()).lineLimit(3)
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
                RowTitle("Episodes")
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
                    .clipShape(.rect(cornerRadius: Theme.radius(8)))
                    .opacity(seen ? 0.5 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text([v.episode.map(String.init), v.title].compactMap { $0 }.joined(separator: ". ")).font(.subheadline.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        if seen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).accessibilityLabel("Watched") }
                        if let r = facts.episodeRatings["\(v.season ?? 1):\(v.episode ?? 0)"] {
                            Label(r.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill").foregroundStyle(Theme.accent)
                        }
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

/// Scores, age rating and the people behind the title.
private struct FactsHeader: View {
    var facts: TitleFacts
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if facts.rating != nil || !facts.scores.isEmpty || facts.certification != nil {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if let c = facts.certification { box(c, "Age rating") }
                        if let r = facts.rating {
                            box(r.formatted(.number.precision(.fractionLength(1))), facts.votes.map { "IMDb · \($0.formatted(.number.notation(.compactName))) votes" } ?? "IMDb")
                        }
                        ForEach(facts.scores) { box($0.value, $0.source) }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if !facts.directors.isEmpty { line(facts.directors.count == 1 ? "Director" : "Directors", facts.directors) }
            if !facts.writers.isEmpty { line(facts.writers.count == 1 ? "Writer" : "Writers", facts.writers) }
        }
    }
    private func box(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.subheadline.bold().monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 12).padding(.vertical, 7).background(Theme.surface, in: .rect(cornerRadius: Theme.radius(10)))
        .accessibilityElement(children: .combine)
    }
    private func line(_ label: String, _ names: [String]) -> some View {
        Text("\(label)  ").foregroundStyle(Theme.muted) + Text(names.prefix(4).joined(separator: ", "))
    }
}

/// Cast, trailers, information, awards and the parents guide.
private struct FactsSections: View {
    var facts: TitleFacts
    var cast: [String]
    @State private var allAwards = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let people = facts.people.isEmpty ? cast.map { TitleFacts.Person(id: $0, name: $0) } : facts.people
        VStack(alignment: .leading, spacing: 22) {
            if !people.isEmpty { section("Cast") { peopleRow(people) } }
            if !facts.trailers.isEmpty { section("Trailers") { trailers } }
            if !facts.rows.isEmpty { section("Information") { table(facts.rows.map { ($0.label, $0.value) }) } }
            if facts.awardsLine != nil || !facts.awards.isEmpty { section("Awards") { awards } }
            if !facts.guide.isEmpty { section("Parents guide") { table(facts.guide.map { ($0.category, $0.severity) }) } }
        }
    }
    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        let content = content()
        return VStack(alignment: .leading, spacing: 10) { RowTitle(title); content }
    }
    @ViewBuilder private func peopleRow(_ people: [TitleFacts.Person]) -> some View {
        if people.contains(where: { $0.image != nil }) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(people) { p in
                        VStack(spacing: 5) {
                            RemoteImage(p.image, side: 100, placeholder: "person.fill").frame(width: 72, height: 72).background(Theme.surface).clipShape(.circle)
                            Text(p.name).font(.caption.weight(.semibold)).lineLimit(2)
                            if let r = p.role { Text(r).font(.caption2).foregroundStyle(Theme.muted).lineLimit(2) }
                        }
                        .multilineTextAlignment(.center).frame(width: 88)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .scrollIndicators(.hidden).frame(height: 145)
        } else {
            Text(people.prefix(12).map(\.name).joined(separator: ", ")).foregroundStyle(Theme.ink.opacity(0.85))
        }
    }
    private var trailers: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(facts.trailers) { t in
                    Button { if let u = URL(string: "https://www.youtube.com/watch?v=\(t.id)") { openURL(u) } } label: {
                        RemoteImage("https://i.ytimg.com/vi/\(t.id)/mqdefault.jpg", side: 200, placeholder: "").frame(width: 200, height: 112)
                            .overlay { Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white).shadow(radius: 4) }
                            .clipShape(.rect(cornerRadius: Theme.radius(10)))
                    }
                    .buttonStyle(.plain).accessibilityLabel("\(t.title), opens YouTube")
                }
            }
        }
        .scrollIndicators(.hidden).frame(height: 112)
    }
    private func table(_ rows: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.0) { label, value in
                HStack(alignment: .top) {
                    Text(label).foregroundStyle(Theme.muted)
                    Spacer(minLength: 16)
                    Text(value).multilineTextAlignment(.trailing)
                }
                .padding(.vertical, 9).padding(.horizontal, 12)
                .accessibilityElement(children: .combine)
                if label != rows.last?.0 { Divider().padding(.leading, 12) }
            }
        }
        .background(Theme.surface, in: .rect(cornerRadius: Theme.radius(12)))
    }
    private var awards: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let l = facts.awardsLine { Text(l) }
            ForEach(allAwards ? facts.awards : Array(facts.awards.prefix(5))) { a in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: a.won ? "trophy.fill" : "trophy").font(.caption).foregroundStyle(a.won ? Theme.accent : Theme.muted)
                        .accessibilityLabel(a.won ? "Won" : "Nominated")
                    Text([a.name, a.year.map(String.init)].compactMap { $0 }.joined(separator: ", ")).foregroundStyle(a.won ? Theme.ink : Theme.muted)
                }
            }
            if facts.awards.count > 5 { Button(allAwards ? "Show less" : "Show all \(facts.awards.count)") { allAwards.toggle() }.frame(minHeight: 40) }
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
            .foregroundStyle(filled ? Theme.look.onAccent : Theme.ink).background(filled ? Theme.accent : Theme.elevated, in: .rect(cornerRadius: Theme.radius(5)))
    }
}
