import SwiftUI
import UniformTypeIdentifiers

/// A title together with the source that can open it.
struct MangaRef: Hashable, Identifiable {
    var source: MangaSource
    var manga: Manga
    var id: String { manga.key }
    @MainActor init?(id: String, home: String?, title: String, cover: String?) {
        guard let p = MangaID.split(id, home), let s = MangaSource.find(p.source) else { return nil }
        self.init(s, Manga(id: p.id, source: p.source, title: title, cover: cover))
    }
    init(_ s: MangaSource, _ m: Manga) { source = s; manga = m }
    var card: ReadingTitle {
        ReadingTitle(id: manga.id, title: manga.title, author: manga.author, text: manga.summary, cover: manga.cover.flatMap(URL.init(string:)), headers: source.headers,
                     facts: [manga.year.map(String.init), manga.status?.capitalized].compactMap { $0 })
    }
}

extension Manga {
    var isOngoing: Bool { ["ongoing", "releasing", "publishing"].contains(status?.lowercased() ?? "") }
}
extension MangaProgress {
    var share: Double { completed == true ? 1 : totalPages > 0 ? Double(page) / Double(totalPages) : 0 }
}

struct MangaHomeView: View {
    enum Subpage: String { case collections, library, search, sources }
    enum Status: String, CaseIterable { case all = "All", completed = "Completed", ongoing = "Ongoing" }
    enum Order: String, CaseIterable { case popular = "Popular", name = "Name", year = "Newest" }
    @State private var store = SourceStore.shared
    @State private var shelf = MangaShelf.shared
    @State private var server = Suwayomi.saved
    @State private var library: [Manga] = []
    @State private var remote: [MangaSource] = []
    @State private var serverError: String?
    @State private var popular = Feed<Manga>()
    @State private var browse = Feed<Manga>()
    @State private var connecting = false
    @State private var importing = false
    @State private var query = ""
    @State private var status = Status.all
    @State private var order = Order.popular
    @State private var shown: MangaRef?
    @State private var page: Subpage?
    @AppStorage("manga.source") private var sourceId = ""
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var sources: [MangaSource] { store.on(.manga).map(MangaSource.script) + remote }
    private var source: MangaSource? { sources.first { $0.id == sourceId } ?? sources.first }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if let source { filled(source) } else { start }
            }
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
        .backdrop()
        .navigationTitle("Manga").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Search all sources", systemImage: "magnifyingglass") { page = .search }.disabled(sources.isEmpty)
            Menu("Sources", systemImage: "square.stack.3d.up") {
                Button("Manage sources", systemImage: "square.stack.3d.up") { page = .sources }
                Button("Import CBZ files", systemImage: "square.and.arrow.down") { importing = true }
                if server == nil { Button("Connect a Suwayomi server", systemImage: "server.rack") { connecting = true } }
                else { Button("Disconnect Suwayomi", systemImage: "server.rack", role: .destructive) { Suwayomi.save(nil); server = nil; library = []; remote = [] } }
            }
        }
        .navigationDestination(item: $shown) { MangaView(source: $0.source, manga: $0.manga) }
        .navigationDestination(item: $page) { p in
            switch p {
            case .collections: if let source { MangaCollections(source: source, sources: sources) }
            case .library: MangaLibraryView()
            case .search: MangaSearchView(sources: sources)
            case .sources: SourcesManager(media: .manga)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "cbz") ?? .zip, .zip], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { _ = Files.importPicked(urls, into: "Comics"); page = .library }
        }
        .sheet(isPresented: $connecting) {
            ServerForm(title: "Suwayomi", placeholder: "http://192.168.1.20:4567", needsLogin: false) { base, user, pass in
                let s = Suwayomi(base: base, user: user, password: pass)
                _ = try await s.sources()
                Suwayomi.save(s)
                server = s
            }
        }
        .task(id: server?.base) { await reach() }
        .task(id: source) {
            guard let s = source else { return }
            await popular.start(s.id) { try await s.browse(search: "", page: $0) }
        }
        .task(id: [source?.id ?? "", query]) {
            guard let s = source else { return }
            let q = query.trimmingCharacters(in: .whitespaces)
            if !q.isEmpty { try? await Task.sleep(for: .milliseconds(600)) }
            if !Task.isCancelled { await browse.start(s.id + "|" + q) { try await s.browse(search: q, page: $0) } }
        }
    }
    private func reach() async {
        guard let server else { return }
        do {
            serverError = nil
            remote = try await server.sources()
            library = try await server.library()
        } catch { if !Task.isCancelled { serverError = error.localizedDescription } }
    }

    @ViewBuilder private func filled(_ s: MangaSource) -> some View {
        VStack(spacing: 14) {
            ReadingHero(items: popular.items.filter { $0.cover != nil }.prefix(5).map { MangaRef(s, $0).card }, style: .manga,
                        isFavorite: { shelf.favorites[$0.id] != nil },
                        favorite: { t in if let m = popular.items.first(where: { $0.id == t.id }) { shelf.toggleFavorite(m) } },
                        open: { t in shown = popular.items.first { $0.id == t.id }.map { MangaRef(s, $0) } })
            entries(s).padding(.horizontal)
        }
        shared
        if !popular.items.isEmpty {
            Rail(title: "Popular Manga", subtitle: "Most read right now", items: Array(popular.items.prefix(20))) { m in card(MangaRef(s, m), Sizes.poster(sizeClass)) }
        } else if let e = popular.error { SourceProblem(text: e) { await popular.load() }.padding(.horizontal) }
        browseSection(s)
    }
    /// What the user has, whichever source is chosen.
    @ViewBuilder private var shared: some View {
        if let serverError { SourceProblem(text: serverError) { await reach() }.padding(.horizontal) }
        if !shelf.current.isEmpty {
            Rail(title: "Continue reading", items: shelf.current.prefix(20).map { ProgressItem(place: $0) }) { i in
                let ref = MangaRef(id: i.id, home: i.place.sourceId, title: i.place.title, cover: i.place.cover)
                Button { shown = ref } label: {
                    ContinueCard(item: ref?.card ?? ReadingTitle(id: i.id, title: i.place.title, cover: i.place.cover.flatMap(URL.init(string:))),
                                 label: ref == nil ? "Its source is not installed here" : i.place.completed == true ? "\(i.place.chapterLabel) · Chapter read" : "\(i.place.chapterLabel) · page \(i.place.page)/\(i.place.totalPages)",
                                 value: i.place.share)
                }
                .buttonStyle(.plain).disabled(ref == nil).opacity(ref == nil ? 0.6 : 1)
                .contextMenu { Button("Remove from this row", systemImage: "xmark") { shelf.hide(i.id) } }
            }
        }
        if !library.isEmpty, let server {
            Rail(title: "Your Suwayomi library", items: library) { m in card(MangaRef(.server(server, id: "", name: "Suwayomi", lang: ""), m), Sizes.poster(sizeClass)) }
        }
    }
    private struct ProgressItem: Identifiable { var place: MangaProgress; var id: String { place.id } }

    private func card(_ r: MangaRef, _ width: CGFloat) -> some View {
        Button { shown = r } label: { MangaCard(ref: r, width: width) }.buttonStyle(.plain)
    }
    private func entries(_ s: MangaSource) -> some View {
        let layout = sizeClass == .regular ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 10))
        let count = shelf.favorites.count
        return layout {
            Button { page = .collections } label: {
                EntryCard(title: "Collections", subtitle: "Most popular, critically acclaimed, award winners and more",
                          covers: popular.items.dropFirst(5).compactMap { $0.cover.flatMap(URL.init(string:)) }.prefix(3).map { $0 }, headers: s.headers)
            }
            Button { page = .library } label: {
                EntryCard(title: "Library", subtitle: count == 0 ? "Your favorites, and comics on this device" : "\(count) favorites",
                          covers: shelf.loved.compactMap { $0.cover.flatMap(URL.init(string:)) }.prefix(3).map { $0 }, icon: "heart")
            }
        }
        .buttonStyle(.plain)
    }
    private func browseSection(_ s: MangaSource) -> some View {
        var list = browse.items.filter { m in
            switch status { case .all: true; case .ongoing: m.isOngoing; case .completed: ["completed", "finished"].contains(m.status?.lowercased() ?? "") }
        }
        if order == .name { list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
        if order == .year { list.sort { $0.year ?? 0 > $1.year ?? 0 } }
        return VStack(alignment: .leading, spacing: 12) {
            RailTitle(title: "Browse manga").padding(.horizontal)
            SearchLine(prompt: "Search \(s.name)", text: $query).padding(.horizontal)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ChoiceMenu(title: "Source", options: sources.map { ($0.id, $0.lang.isEmpty ? $0.name : "\($0.name) (\($0.lang.uppercased()))") }, value: Binding { s.id } set: { sourceId = $0 })
                    ChoiceMenu(title: "Status", options: Status.allCases.map { ($0, $0.rawValue) }, value: $status)
                    ChoiceMenu(title: "Sort", options: Order.allCases.map { ($0, $0.rawValue) }, value: $order)
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            CoverGrid(items: list, end: { Task { await browse.load() } }) { m, w in card(MangaRef(s, m), w) }
            FeedFooter(feed: browse, isEmpty: list.isEmpty)
        }
    }

    /// Shown until there is a source, as on the desktop.
    @ViewBuilder private var start: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.overlay(alignment: .trailing) { Image("manga-hero").resizable().aspectRatio(contentMode: .fill).frame(height: 420, alignment: .trailing) }.clipped()
                .opacity(Theme.look.isLight ? 0.5 : 0.8).fadesOut(from: 0)
                .mask { LinearGradient(colors: [.black.opacity(Theme.look.isLight ? 0.15 : 0.6), .black], startPoint: .leading, endPoint: .trailing) }
            VStack(alignment: .leading, spacing: 12) {
                Text("Manga").font(.caption.weight(.semibold)).textCase(.uppercase).kerning(1.6).foregroundStyle(Theme.accent)
                Text("Enable manga sources").font(.system(.title, design: Theme.look.heading).weight(.medium))
                Text("Works with the same sources as Harbor on the desktop: Harbor and Mangayomi repositories, website configs and Suwayomi. Harbor itself comes without any. Sign in to your Harbor account in Settings to bring yours along.")
                    .font(.subheadline).foregroundStyle(Theme.muted)
                Wrap(spacing: 10) {
                    Button { page = .sources } label: { Label("Add sources", systemImage: "plus") }.buttonStyle(PillButton(kind: .main))
                    Button { page = .library } label: { Label("Library", systemImage: "books.vertical") }.buttonStyle(PillButton())
                    if server == nil { Button { connecting = true } label: { Label("Connect Suwayomi", systemImage: "server.rack") }.buttonStyle(PillButton()) }
                    else if serverError == nil { ProgressView().frame(height: 44) }
                }
                Text("Tachiyomi and Mihon sources are Android apps and need a Suwayomi server.").font(.caption).foregroundStyle(Theme.subtle)
            }
            .frame(maxWidth: 560, alignment: .leading).padding(.horizontal, sizeClass == .regular ? 40 : 16).padding(.bottom, 10)
        }
        .frame(height: 460)
        shared
    }
}

struct MangaCard: View {
    var ref: MangaRef
    var width: CGFloat
    @State private var shelf = MangaShelf.shared
    var body: some View {
        CoverCard(item: ref.card, width: width, isBook: false, progress: shelf.progress[ref.manga.id].map { ($0.share, $0.share, $0.chapterLabel) })
    }
}

/// Favorites, everything that was read, and comics on this device.
struct MangaLibraryView: View {
    enum Part: String, CaseIterable { case favorites = "Favorites", lists = "Lists", marks = "Bookmarks", history = "History", device = "On this device" }
    /// A bookmark, and the title it is in.
    private struct Place: Hashable, Identifiable { var ref: MangaRef; var mark: MangaMark; var id: String { mark.id } }
    @State private var lists = MangaLists.shared
    @State private var place: Place?
    @State private var list: String?
    @State private var shelf = MangaShelf.shared
    @State var part = Part.favorites
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var shown: MangaRef?
    @State private var file: URL?
    private struct Item: Identifiable { var id: String; var title: String; var cover: String?; var ref: MangaRef? }
    private var items: [Item] {
        part == .favorites
            ? shelf.loved.map { Item(id: $0.id, title: $0.title, cover: $0.cover, ref: MangaRef(id: $0.id, home: $0.sourceId, title: $0.title, cover: $0.cover)) }
            : shelf.recent.map { Item(id: $0.id, title: $0.title, cover: $0.cover, ref: MangaRef(id: $0.id, home: $0.sourceId, title: $0.title, cover: $0.cover)) }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { ForEach(Part.allCases, id: \.self) { p in Chip(title: p.rawValue, on: part == p) { part = p } } }.padding(.horizontal)
                }
                .scrollIndicators(.hidden)
                if part == .device {
                    if files.isEmpty { EmptyNote(text: "CBZ files you import are kept here.").padding(.horizontal) }
                    CoverGrid(items: files) { f, w in
                        Button { file = f } label: { CoverCard(item: ReadingTitle(id: f.path, title: f.deletingPathExtension().lastPathComponent), width: w, isBook: false) }.buttonStyle(.plain)
                            .contextMenu { Button("Delete the file", systemImage: "trash", role: .destructive) { try? FileManager.default.removeItem(at: f); refresh() } }
                    }
                    Button("Import CBZ files", systemImage: "square.and.arrow.down") { importing = true }.buttonStyle(PillButton()).frame(maxWidth: .infinity)
                } else if part == .marks {
                    let marks = shelf.allMarks
                    if marks.isEmpty { EmptyNote(text: "Pages you bookmark in the reader will appear here.").padding(.horizontal) }
                    LazyVStack(spacing: 10) {
                        ForEach(marks) { m in
                            let ref = MangaRef(id: m.mangaId, home: m.sourceId, title: m.title, cover: m.cover)
                            MangaMarkRow(mark: m, showsTitle: true) { place = ref.map { Place(ref: $0, mark: m) } }.opacity(ref == nil ? 0.5 : 1)
                        }
                    }
                    .padding(.horizontal)
                } else if part == .lists {
                    if lists.lists.isEmpty { EmptyNote(text: "Collect titles in lists of your own.").padding(.horizontal) }
                    LazyVStack(spacing: 10) {
                        ForEach(lists.sorted) { l in Button { list = l.id } label: { MangaListRow(list: l) }.buttonStyle(.plain) }
                    }
                    .padding(.horizontal)
                    Button("New list", systemImage: "plus") { NameQuestion.shared.ask("New list", "") { lists.create($0) } }
                        .buttonStyle(PillButton()).frame(maxWidth: .infinity).disabled(lists.lists.count >= MangaLists.most)
                } else {
                    let items = items
                    if items.isEmpty { EmptyNote(text: part == .favorites ? "Titles you give a heart will appear here." : "What you read will appear here.").padding(.horizontal) }
                    CoverGrid(items: items) { i, w in
                        Button { shown = i.ref } label: {
                            if let r = i.ref { MangaCard(ref: r, width: w) }
                            else { CoverCard(item: ReadingTitle(id: i.id, title: i.title, author: "Source not installed", cover: i.cover.flatMap(URL.init(string:))), width: w, isBook: false).opacity(0.5) }
                        }
                        .buttonStyle(.plain).disabled(i.ref == nil)
                    }
                }
            }
            .padding(.vertical)
        }
        .backdrop()
        .navigationTitle("Library").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $place) { MangaView(source: $0.ref.source, manga: $0.ref.manga, mark: $0.mark) }
        .navigationDestination(item: $list) { MangaListView(id: $0) }
        .navigationDestination(item: $shown) { MangaView(source: $0.source, manga: $0.manga) }
        .fullScreenCover(item: $file) { ComicFileView(file: $0) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "cbz") ?? .zip, .zip], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { _ = Files.importPicked(urls, into: "Comics"); refresh() }
        }
        .onAppear {
            refresh()
            if shelf.favorites.isEmpty, part == .favorites { part = files.isEmpty ? part : .device }
        }
    }
    private func refresh() { files = Files.list("Comics", extensions: ["cbz", "zip"]) }
}

private struct MangaListRow: View {
    var list: MangaList
    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: -22) {
                ForEach(list.items.prefix(3)) { i in
                    RemoteImage(i.poster, side: 66, placeholder: "book.pages").frame(width: 44, height: 62).background(Theme.elevated)
                        .clipShape(.rect(cornerRadius: Theme.radius(6))).overlay { RoundedRectangle(cornerRadius: Theme.radius(6)).stroke(Theme.edge) }
                }
                if list.items.isEmpty { Image(systemName: "square.stack").font(.title2).foregroundStyle(Theme.muted).frame(width: 44, height: 62) }
            }
            .frame(width: 90, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(list.name).font(.headline).lineLimit(1)
                if let d = list.description, !d.isEmpty { Text(d).font(.caption).foregroundStyle(Theme.muted).lineLimit(2) }
                Text(list.items.count == 1 ? "1 title" : "\(list.items.count) titles").font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.subtle)
        }
        .padding(12).background(Theme.elevated.opacity(0.6), in: .rect(cornerRadius: Theme.radius(14))).contentShape(.rect)
    }
}

private struct MangaListView: View {
    var id: String
    @State private var lists = MangaLists.shared
    @State private var shown: MangaRef?
    /// The desktop's lists do not say where a title comes from, so it is looked for in all sources.
    @State private var wanted: MangaCollections.Query?
    @Environment(\.dismiss) private var dismiss
    private var list: MangaList? { lists.lists.first { $0.id == id } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let d = list?.description, !d.isEmpty { Text(d).foregroundStyle(Theme.muted).padding(.horizontal) }
                if list?.items.isEmpty != false { EmptyNote(text: "Open a title and choose Add to list.").padding(.horizontal) }
                CoverGrid(items: list?.items ?? []) { i, w in
                    let ref = MangaRef(id: i.id, home: lists.home(of: i.id), title: i.name, cover: i.poster)
                    Button { if let ref { shown = ref } else { wanted = .init(text: i.name) } } label: {
                        if let ref { MangaCard(ref: ref, width: w) }
                        else { CoverCard(item: ReadingTitle(id: i.id, title: i.name, cover: i.poster.flatMap(URL.init(string:))), width: w, isBook: false) }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { if let list { Button("Remove from list", systemImage: "minus.circle", role: .destructive) { lists.remove(i.id, from: list) } } }
                }
            }
            .padding(.vertical)
        }
        .backdrop()
        .navigationTitle(list?.name ?? "").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let list {
                Menu("List", systemImage: "ellipsis.circle") {
                    Button("Rename", systemImage: "pencil") { NameQuestion.shared.ask("Rename list", list.name) { lists.rename(list, $0) } }
                    Button("Delete list", systemImage: "trash", role: .destructive) { dismiss(); lists.delete(list) }
                }
            }
        }
        .navigationDestination(item: $shown) { MangaView(source: $0.source, manga: $0.manga) }
        .navigationDestination(item: $wanted) { MangaSearchView(sources: MangaSource.all, query: $0.text) }
    }
}

private struct MangaCollections: View {
    struct Query: Hashable { var text: String }
    var source: MangaSource
    var sources: [MangaSource]
    @State private var shown: MangaRef?
    @State private var query: Query?
    var body: some View {
        CollectionsView<Manga>(collections: ReadingCollection.manga, isBook: false,
                               find: { t in ReadingCollection.match(t, in: (try? await source.browse(search: t, page: 1).items) ?? []) { $0.title } },
                               title: { MangaRef(source, $0).card }, open: { shown = MangaRef(source, $0) }, search: { query = Query(text: $0) })
            .navigationDestination(item: $shown) { MangaView(source: $0.source, manga: $0.manga) }
            .navigationDestination(item: $query) { MangaSearchView(sources: sources, query: $0.text) }
    }
}

/// Asks every source at once and shows each answer as it arrives.
struct MangaSearchView: View {
    var sources: [MangaSource]
    @State var query = ""
    @State private var found: [(source: MangaSource, items: [Manga])] = []
    @State private var waiting = 0
    @State private var shown: MangaRef?
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                SearchLine(prompt: "Search all sources", text: $query).padding(.horizontal)
                ForEach(found, id: \.source.id) { f in
                    Rail(title: f.source.name, items: f.items) { m in
                        Button { shown = MangaRef(f.source, m) } label: { MangaCard(ref: MangaRef(f.source, m), width: Sizes.poster(sizeClass)) }.buttonStyle(.plain)
                    }
                }
                if waiting > 0 { HStack { ProgressView(); Text("Asking \(waiting) more").foregroundStyle(Theme.muted) }.padding(.horizontal) }
                else if found.isEmpty, !query.isEmpty { EmptyNote(text: "Nothing was found.").padding(.horizontal) }
            }
            .padding(.vertical)
        }
        .backdrop()
        .navigationTitle("Search manga").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $shown) { MangaView(source: $0.source, manga: $0.manga) }
        .task(id: query) {
            found = []
            waiting = 0
            let query = query.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { return }
            waiting = sources.count
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            // A few at a time: each running source costs memory and processor time.
            await withTaskGroup(of: (MangaSource, [Manga]).self) { group in
                var rest = sources[...]
                func add() {
                    guard let s = rest.popFirst() else { return }
                    group.addTask { (s, (try? await s.browse(search: query, page: 1).items) ?? []) }
                }
                for _ in 0..<4 { add() }
                for await (s, items) in group {
                    guard !Task.isCancelled else { break }
                    waiting -= 1
                    if !items.isEmpty { found.append((s, items)) }
                    add()
                }
            }
        }
    }
}

struct MangaView: View {
    var source: MangaSource
    @State var manga: Manga
    /// Opens the reader at this bookmark.
    @State var mark: MangaMark?
    @State private var shelf = MangaShelf.shared
    @State private var lists = MangaLists.shared
    @State private var chapters: [MangaChapter] = []
    @State private var isLoading = true
    @State private var error: String?
    @State private var group = ""
    @State private var similar: [Manga] = []
    @State private var open: Opening?
    @State private var shown: MangaRef?
    @State private var searching = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    private struct Opening: Identifiable { var chapter: MangaChapter; var page: Int; var isPrivate: Bool; var id: String { chapter.id } }

    private var place: MangaProgress? { shelf.progress[manga.id] }
    private func isRead(_ c: MangaChapter) -> Bool { c.isRead || shelf.read[manga.id]?.contains(c.id) == true }
    private var groups: [String] { Array(Set(chapters.compactMap(\.group).filter { !$0.isEmpty })).sorted() }
    /// Newest first, of the chosen translators.
    private var visible: [MangaChapter] { group.isEmpty ? chapters : chapters.filter { $0.group == group } }
    /// The chapter the user is in, or the one after it when it is finished.
    private var next: MangaChapter? {
        if let place, let i = chapters.firstIndex(where: { $0.id == place.chapterId }) {
            return place.completed == true ? (i > 0 ? chapters[i - 1] : nil) : chapters[i]
        }
        return chapters.last { !isRead($0) }
    }
    private func start(_ c: MangaChapter) -> Int {
        if let place, place.chapterId == c.id, place.completed != true { return place.page - 1 }
        return isRead(c) ? 0 : c.lastPage
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                DetailHeader(item: facts, altTitle: manga.altTitle, isOngoing: manga.isOngoing, status: manga.status?.capitalized, genres: Array((manga.genres ?? []).prefix(8)),
                             isBook: false, empty: "No description yet.") { actions }
                if let error { SourceProblem(text: error) { await load() }.padding(.horizontal) }
                else if isLoading, chapters.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                if !chapters.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        if groups.count > 1 { ChoiceMenu(title: "Translated by", options: [("", "Everyone")] + groups.map { ($0, $0) }, value: $group).padding(.horizontal) }
                        ChapterSection(chapters: visible.map { c in
                            ChapterLine(id: c.id, number: c.number, title: c.title, note: [c.group, c.date.flatMap(Self.day)].compactMap { $0 }.joined(separator: " · "),
                                        volume: c.volume, isRead: isRead(c), isHere: place?.chapterId == c.id && place?.completed != true)
                        }, givenNewestFirst: true) { id in if let c = chapters.first(where: { $0.id == id }) { read(c) } }
                    }
                }
                if !similar.isEmpty {
                    Rail(title: "Recommended", items: similar) { m in
                        Button { shown = MangaRef(source, m) } label: { MangaCard(ref: MangaRef(source, m), width: Sizes.poster(sizeClass)) }.buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 30)
        }
        .backdrop()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(shelf.favorites[manga.id] == nil ? "Add to favorites" : "Remove from favorites",
                   systemImage: shelf.favorites[manga.id] == nil ? "heart" : "heart.fill") { shelf.toggleFavorite(manga) }
        }
        .navigationDestination(item: $shown) { MangaView(source: $0.source, manga: $0.manga) }
        .navigationDestination(isPresented: $searching) { MangaSearchView(sources: MangaSource.all, query: manga.title) }
        .fullScreenCover(item: $open, onDismiss: { if case .server = source { Task { await load() } } }) { o in
            let order = Array(visible.contains(o.chapter) ? visible.reversed() : chapters.reversed())
            MangaReader(title: manga.title, chapters: order.map { .init(id: $0.id, title: $0.title) }, index: order.firstIndex(of: o.chapter) ?? 0, start: o.page, isPrivate: o.isPrivate,
                        load: { i in
                            try await source.pages(order[i]).enumerated().map { ComicPage(id: $0.offset, source: .remote($0.element.url, $0.element.headers)) }
                        }, turned: { i, p, total in
                            MangaShelf.shared.record(manga, order[i], page: p, of: total)
                            if case .server(let s, _, _, _) = source, let id = order[i].serverId { Task { await s.report(id, page: p, read: p >= total - 1) } }
                        }, marks: .init(list: { MangaShelf.shared.marks(of: manga.id) }, add: { i, p, total in MangaShelf.shared.mark(manga, order[i], page: p, of: total) }))
        }
        .task {
            if let full = try? await source.detail(manga) { manga = full }
            await load()
            if let m = mark, let c = chapters.first(where: { $0.id == m.chapterId }) { open = Opening(chapter: c, page: m.page - 1, isPrivate: false) }
            mark = nil
        }
        .task {
            guard similar.isEmpty, let list = try? await source.browse(search: "", page: 1).items else { return }
            similar = Array(list.filter { $0.id != manga.id }.shuffled().prefix(15))
        }
    }
    private var facts: ReadingTitle {
        var t = MangaRef(source, manga).card
        t.facts = [source.name, manga.year.map(String.init), chapters.isEmpty ? nil : "\(chapters.count) chapters"].compactMap { $0 }
        return t
    }
    private static func day(_ s: String) -> String? {
        guard let d = try? Date(String(s.prefix(10)), strategy: .iso8601.year().month().day()) else { return nil }
        return d.formatted(.dateTime.day().month(.abbreviated).year())
    }
    @ViewBuilder private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !chapters.isEmpty {
                Wrap(spacing: 10) {
                    if let next {
                        let p = start(next)
                        Button { read(next) } label: { Label(place == nil ? "Read now" : p > 0 ? "Resume Ch. \(next.number ?? "") · p \(p + 1)" : "Read Ch. \(next.number ?? next.title)", systemImage: "book") }
                            .buttonStyle(PillButton(kind: .main))
                    }
                    if place != nil, let first = chapters.last { Button("Start from the beginning") { open = Opening(chapter: first, page: 0, isPrivate: false) }.buttonStyle(PillButton()) }
                    if let latest = chapters.first, latest.id != next?.id { Button("Read latest") { read(latest) }.buttonStyle(PillButton()) }
                    Menu {
                        if let c = next ?? chapters.last { Button("Read privately", systemImage: "eye.slash") { open = Opening(chapter: c, page: start(c), isPrivate: true) } }
                        Button("Mark as completed", systemImage: "checkmark.circle") { shelf.finish(manga, chapters) }
                        Button("Find on your sources", systemImage: "square.stack.3d.up") { searching = true }
                    } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).background(Theme.ink.opacity(0.09), in: .circle) }
                        .foregroundStyle(Theme.ink).accessibilityLabel("More")
                }
            }
            Menu {
                ForEach(lists.sorted) { l in
                    Button { lists.toggle(manga, in: l) } label: { Label(l.name, systemImage: lists.holds(l, manga.id) ? "checkmark" : "square.stack") }
                }
                Divider()
                Button("New list", systemImage: "plus") {
                    NameQuestion.shared.ask("New list", "") { if let l = lists.create($0) { lists.toggle(manga, in: l) } }
                }
                .disabled(lists.lists.count >= MangaLists.most)
            } label: {
                let count = lists.lists.filter { lists.holds($0, manga.id) }.count
                Label(count == 0 ? "Add to list" : count == 1 ? "In 1 list" : "In \(count) lists", systemImage: "text.badge.plus").font(.subheadline.weight(.medium)).frame(minHeight: 40).contentShape(.rect)
            }
            .foregroundStyle(Theme.ink)
            if let place {
                Text(place.completed == true ? "\(place.chapterLabel) · Read" : "\(place.chapterLabel) · page \(place.page) of \(place.totalPages)").font(.caption).foregroundStyle(Theme.accent)
            }
        }
    }
    private func read(_ c: MangaChapter) { open = Opening(chapter: c, page: start(c), isPrivate: false) }
    private func load() async {
        isLoading = true
        do {
            error = nil
            chapters = try await source.chapters(manga)
            if chapters.isEmpty { error = "No chapters were found." }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        isLoading = false
    }
}

private struct ComicFileView: View {
    var file: URL
    private var key: String { "comic.\(file.lastPathComponent)" }
    var body: some View {
        let title = file.deletingPathExtension().lastPathComponent
        MangaReader(title: title, chapters: [.init(id: file.path, title: title)], index: 0, start: UserDefaults.standard.integer(forKey: key), load: { _ in
            let file = file
            let zip = try await Task.detached { try ZipArchive(url: file) }.value
            return zip.images.enumerated().map { ComicPage(id: $0.offset, source: .zip(zip, $0.element)) }
        }, turned: { _, p, total in UserDefaults.standard.set(p >= total - 1 ? 0 : p, forKey: key) })
    }
}
