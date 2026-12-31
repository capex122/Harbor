import SwiftUI

struct CatalogRef: Hashable, Identifiable {
    var title: String
    var transport: String
    var type: String
    var catalog: String
    var genre: String?
    var genres: [String] = []
    var paged = false
    var id: String { "\(transport)|\(type)|\(catalog)|\(genre ?? "")" }

    func load() async throws -> [Meta] { await Access.shown(try await page()) }
    /// Everything the addon has at this place, also what this profile does not see.
    func page(skip: Int = 0) async throws -> [Meta] {
        var extras: [(String, String)] = []
        if let genre { extras.append(("genre", genre)) }
        if skip > 0 { extras.append(("skip", String(skip))) }
        return try await AddonClient.catalog(transport, type: type, id: catalog, extras: extras)
    }
}

struct HomeView: View {
    enum Filter: String, CaseIterable { case all = "All", movies = "Movies", shows = "Shows", anime = "Anime" }
    @State private var store = AddonStore.shared
    @State private var library = Library.shared
    @State private var filter = Filter.all
    @State private var hero: Meta?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if let hero { HeroView(meta: hero) }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Filter.allCases.filter { $0 == .all || !Access.hides($0.rawValue.lowercased()) }, id: \.self) { f in Chip(title: f.rawValue, on: filter == f) { filter = f } }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)
                if filter == .all, !library.continueWatching.isEmpty { continueRow }
                ForEach(rows) { CatalogRow(ref: $0) }
                if store.addons.isEmpty { emptyState }
            }
            .padding(.bottom, 24)
        }
        .backdrop()
        .navigationTitle("Harbor")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(filter.rawValue)|\(store.enabled.count)") {
            if let list = try? await rows.first?.load() { hero = list.first { $0.background != nil } ?? list.first }
        }
        .refreshable {
            await store.start()
            try? await StremioAccount.shared.sync(force: true)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if store.isLoading { ProgressView().frame(maxWidth: .infinity).padding(60) } else {
            Message(title: "Nothing loaded", icon: "wifi.slash", text: "Check your connection, then pull down to try again.")
        }
    }

    private var rows: [CatalogRef] {
        var out: [CatalogRef] = []
        for a in store.enabled {
            for c in a.manifest.catalogs ?? [] where !c.requiresExtra {
                let isAnime = c.type == "anime" || c.id.contains("anime") || a.manifest.id.contains("kitsu")
                switch filter {
                case .all: break
                case .movies: if isAnime || c.type != "movie" { continue }
                case .shows: if isAnime || c.type != "series" { continue }
                case .anime: if !isAnime { continue }
                }
                let kind = isAnime ? "" : c.type == "movie" ? "movies" : c.type == "series" ? "shows" : c.type
                let base = c.name ?? a.manifest.name
                out.append(CatalogRef(title: isAnime ? base : "\(base) \(kind)", transport: a.transportUrl, type: c.type, catalog: c.id,
                                      genres: c.genres, paged: c.supports("skip")))
            }
        }
        // The desktop app fills these pages with genre rails too.
        if filter == .movies || filter == .shows, store.enabled.contains(where: { $0.transportUrl == AddonClient.cinemeta }) {
            for g in ["Action", "Comedy", "Drama", "Thriller", "Animation", "Crime", "Sci-Fi", "Horror", "Family", "Documentary"]
            where !(g == "Horror" && filter == .shows) {
                out.append(CatalogRef(title: g, transport: AddonClient.cinemeta, type: filter == .movies ? "movie" : "series",
                                      catalog: "top", genre: g, paged: true))
            }
        }
        return out
    }

    private var continueRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            RowTitle("Continue watching").padding(.horizontal)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(library.continueWatching.prefix(20)) { e in
                        NavigationLink(value: e.meta) {
                            VStack(alignment: .leading, spacing: 6) {
                                RemoteImage(e.background ?? e.poster, side: 230).frame(width: 230, height: 130)
                                    .overlay(alignment: .bottom) { ProgressLine(value: e.current?.fraction ?? 0).padding(8) }
                                    .pictureFrame(12)
                                Text(e.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(e.episodeLabel ?? remaining(e)).font(.caption).foregroundStyle(Theme.muted)
                            }
                            .frame(width: 230, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Remove from this row", systemImage: "eye.slash") { library.removeFromContinue(e.id) }
                        }
                    }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
        }
    }
    private func remaining(_ e: LibraryEntry) -> String {
        guard let p = e.current else { return "" }
        return "\(max(1, Int((p.duration - p.position) / 60))) min left"
    }
}

private struct HeroView: View {
    var meta: Meta
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        let l = Theme.look, card = RoundedRectangle(cornerRadius: Theme.radius(18))
        NavigationLink(value: meta) {
            if l.cardHero {
                picture.overlay {
                    LinearGradient(stops: [.init(color: Theme.surface.opacity(0.96), location: 0), .init(color: Theme.surface.opacity(0.82), location: 0.22), .init(color: .clear, location: 0.65)],
                                   startPoint: .bottom, endPoint: .top)
                }
                .overlay(alignment: .bottomLeading) { copy }
                .clipShape(card)
                .overlay { card.stroke(l.edge) }
                .shadow(color: .black.opacity(l.shadows ? 0.16 : 0), radius: l.shadows ? 14 : 0, y: l.shadows ? 8 : 0)
                .padding(.horizontal).padding(.top, 6)
            } else {
                picture.fadesOut().overlay(alignment: .bottomLeading) { copy }
            }
        }
        .buttonStyle(.plain)
    }
    private var picture: some View {
        RemoteImage(meta.background ?? meta.poster, side: Sizes.banner(sizeClass), placeholder: "").bannerHeight(0.42)
    }
    private var copy: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meta.name).font(.system(.title2, design: Theme.look.id == Look.harbor.id ? .default : Theme.look.heading).bold()).lineLimit(2).minimumScaleFactor(0.7)
            FactsLine(meta: meta)
        }
        .multilineTextAlignment(.leading)
        .padding()
    }
}

struct FactsLine: View {
    var meta: Meta
    var body: some View {
        HStack(spacing: 10) {
            if let r = meta.imdbRating {
                Label(r, systemImage: "star.fill").foregroundStyle(Theme.accent).accessibilityLabel("Rated \(r)")
            }
            if let y = meta.releaseInfo { Text(y) }
            if let r = meta.runtime { Text(r) }
            if let g = meta.genres?.prefix(2), !g.isEmpty { Text(g.joined(separator: ", ")).lineLimit(1) }
        }
        .font(.footnote).foregroundStyle(Theme.muted)
    }
}

struct PosterCard: View {
    var meta: Meta
    /// In a grid the column decides the width.
    var inGrid = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var library = Library.shared
    var body: some View {
        NavigationLink(value: meta) {
            VStack(alignment: .leading, spacing: 6) {
                RemoteImage(meta.poster, side: 250)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .pictureFrame()
                Text(meta.name).font(.caption.weight(.medium)).lineLimit(1)
            }
            .frame(width: inGrid ? nil : Sizes.poster(sizeClass))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(meta.name)
        .contextMenu {
            Button(library.isSaved(meta.id) ? "Remove from library" : "Add to library",
                   systemImage: library.isSaved(meta.id) ? "bookmark.slash" : "bookmark") { library.toggleSaved(meta) }
        }
    }
}

/// Loads only when it scrolls into view.
private struct CatalogRow: View {
    var ref: CatalogRef
    @State private var items: [Meta] = []
    @State private var failed = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if failed { Color.clear.frame(height: 0) } else {
            VStack(alignment: .leading, spacing: 10) {
                NavigationLink(value: ref) {
                    HStack(spacing: 5) {
                        RowTitle(ref.title)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.muted)
                    }
                    .frame(minHeight: 32).contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.horizontal)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        if items.isEmpty {
                            ForEach(0..<8, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: Theme.radius(10)).fill(Theme.surface).frame(width: Sizes.poster(sizeClass), height: Sizes.poster(sizeClass) * 1.5)
                                    .frame(maxHeight: .infinity, alignment: .top)
                            }
                        }
                        ForEach(items) { PosterCard(meta: $0) }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)
                .frame(height: Sizes.posterRow(sizeClass))
            }
            .task(id: ref) {
                guard items.isEmpty else { return }
                do { items = Array(try await ref.load().prefix(30)); failed = items.isEmpty }
                catch { if !Task.isCancelled { failed = true } }
            }
        }
    }
}

struct CatalogView: View {
    var ref: CatalogRef
    @State private var genre: String?
    @State private var items: [Meta] = []
    @State private var isLoading = false
    @State private var atEnd = false
    /// Everything that was received, also what this profile does not see.
    @State private var taken: Set<String> = []
    @State private var error: String?

    var body: some View {
        ScrollView {
            PosterGrid(items: items) { Task { await more() } }
            if isLoading { ProgressView().padding() }
            if items.isEmpty, !isLoading, let error { Message(title: "Could not load", icon: "wifi.slash", text: error) }
        }
        .backdrop()
        .navigationTitle(ref.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !ref.genres.isEmpty {
                Menu(genre ?? "Genre") {
                    Picker("Genre", selection: $genre) {
                        Text("All").tag(String?.none)
                        ForEach(ref.genres, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                }
            }
        }
        .task(id: genre) {
            items = []
            taken = []
            atEnd = false
            isLoading = false
            await more()
        }
    }

    private func more() async {
        guard !isLoading, !atEnd, items.isEmpty || ref.paged else { return }
        isLoading = true
        error = nil
        var r = ref
        r.genre = genre ?? ref.genre
        let asked = genre
        do {
            // A page may hold nothing this profile sees, so a few are asked for before giving up.
            for _ in 0..<5 {
                let page = try await r.page(skip: taken.count)
                guard asked == genre else { return }
                let new = page.filter { !taken.contains($0.id) }
                taken.formUnion(new.map(\.id))
                let shown = Access.shown(new)
                items += shown
                atEnd = new.isEmpty
                if atEnd || !shown.isEmpty || !ref.paged { break }
            }
        } catch {
            guard asked == genre else { return }
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

struct PosterGrid: View {
    var items: [Meta]
    var reachedEnd: () -> Void = {}
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 140 : 100, maximum: 190), spacing: 12)], spacing: 16) {
            ForEach(items) { m in
                PosterCard(meta: m, inGrid: true).onAppear { if m.id == items.last?.id { reachedEnd() } }
            }
        }
        .padding()
    }
}

struct SearchView: View {
    @State private var query = ProcessInfo.processInfo.environment["HARBOR_QUERY"] ?? ""
    @State private var groups: [(title: String, items: [Meta])] = []
    @State private var isSearching = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var store = AddonStore.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if isSearching { ProgressView().frame(maxWidth: .infinity).padding() }
                ForEach(groups, id: \.title) { g in
                    VStack(alignment: .leading, spacing: 10) {
                        RowTitle(g.title).padding(.horizontal)
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 12) { ForEach(g.items) { PosterCard(meta: $0) } }.padding(.horizontal)
                        }
                        .scrollIndicators(.hidden).frame(height: Sizes.posterRow(sizeClass))
                    }
                }
                if groups.isEmpty, !isSearching {
                    if query.count < 2 { Message(title: "Search", icon: "magnifyingglass", text: "Find movies, shows and anime from all your addons.") }
                    else { ContentUnavailableView.search(text: query) }
                }
            }
            .padding(.vertical)
        }
        .backdrop()
        .navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows, anime")
        .autocorrectionDisabled()
        .task(id: "\(query)|\(store.enabled.count)") { await search() }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { groups = []; isSearching = false; return }
        // Wait for a pause in typing, so a word costs one request and not eight.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        isSearching = true
        let targets = store.enabled.flatMap { a in (a.manifest.catalogs ?? []).filter { $0.supports("search") }.map { (a, $0) } }
        let found = await withTaskGroup(of: (Int, String, [Meta]).self) { group in
            for (i, (a, c)) in targets.enumerated() {
                group.addTask {
                    let items = (try? await AddonClient.catalog(a.transportUrl, type: c.type, id: c.id, extras: [("search", q)])) ?? []
                    let name = a.manifest.id.contains("kitsu") ? "Anime" : c.type == "movie" ? "Movies" : c.type == "series" ? "Shows" : c.type.capitalized
                    return (i, name, await Access.shown(items))
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        guard !Task.isCancelled else { return }
        var out: [(title: String, items: [Meta])] = []
        for (_, title, items) in found.sorted(by: { $0.0 < $1.0 }) where !items.isEmpty {
            if let i = out.firstIndex(where: { $0.title == title }) {
                let known = Set(out[i].items.map(\.id))
                out[i].items += items.filter { !known.contains($0.id) }
            } else { out.append((title, items)) }
        }
        groups = out
        isSearching = false
    }
}
