import SwiftUI
import UniformTypeIdentifiers

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// A place to browse for books.
enum BookShop: Hashable, Sendable {
    case gutenberg, source(BookSource)
    var name: String { switch self { case .gutenberg: "Project Gutenberg"; case .source(let s): s.name } }
    var key: String { switch self { case .gutenberg: "gutenberg"; case .source(let s): s.record.key } }
    func browse(search: String, page: Int) async throws -> (books: [Book], more: Bool) {
        switch self {
        case .gutenberg: try await Gutendex.books(search: search, page: page)
        case .source(let s): try await s.browse(search: search, page: page)
        }
    }
    @MainActor static var all: [BookShop] { BookSource.all.map { .source($0) } + [.gutenberg] }
    @MainActor static func of(_ b: Book) -> BookShop? {
        guard let p = b.parts?.provider else { return nil }
        return p == Gutendex.provider ? .gutenberg : BookSource.find(p).map { .source($0) }
    }
}

/// What the reader is asked to open.
enum BookTarget: Identifiable {
    case file(URL, Book?), source(BookSource, Book)
    var id: String { switch self { case .file(let u, _): u.absoluteString; case .source(_, let b): b.id } }

    func resolve() async throws -> ReadableBook {
        switch self {
        case .source(let s, let b): return .source(s, b)
        case .file(let f, let b):
            let e = try await Task.detached { try Epub.open(f) }.value
            var r = ReadableBook.epub(f, e, id: b?.id, item: b?.parts?.item)
            if let b { r.author = b.author; r.cover = b.cover }
            return r
        }
    }
    @MainActor static func book(_ b: Book) -> BookTarget? {
        guard let p = b.parts else { return nil }
        if let s = BookSource.find(p.provider) { return .source(s, b) }
        let f = file(b)
        return p.provider == Gutendex.provider && FileManager.default.fileExists(atPath: f.path) ? .file(f, b) : nil
    }
    static func file(_ b: Book) -> URL {
        let safe = b.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: " ").prefix(80)
        return Files.documents("Books").appending(path: "\(safe).epub")
    }
}

extension Book {
    var card: ReadingTitle {
        ReadingTitle(id: id, title: title, author: author, text: summary, cover: cover,
                     facts: [year.map(String.init), chapters.map { "\($0) chapters" }, volumes.map { "\($0) volumes" }].compactMap { $0 })
    }
    var isOngoing: Bool { ["ongoing", "releasing", "publishing"].contains(status?.lowercased() ?? "") }
}

extension BookPlace {
    var whole: Double { (bookProgress ?? 0) / 100 }
}

/// Filters and orders of the desktop's Browse eBooks (src/lib/ebook/browse-filters.ts). They work on what is loaded.
struct BookFilter: Equatable {
    enum Order: String, CaseIterable { case source = "Default", name = "Name", chapters = "Chapters", rating = "Rating", trending = "Trending" }
    var genre = ""
    var status = ""
    var language = ""
    var order = Order.source
    static let statuses = [("", "Any"), ("ongoing", "Ongoing"), ("completed", "Completed"), ("hiatus", "Hiatus")]
    static let genres = ["Cheat system", "Comedy", "Cultivation", "Fantasy", "LitRPG", "Mystery", "Romance", "Sci-fi", "Slice of Life", "Sports", "Thriller"]
    private static let aliases = ["Sci-fi": ["science fiction", "sci fi"], "Mystery": ["detective"], "Cheat system": ["cheat", "system"], "Cultivation": ["xianxia", "xuanhuan"],
                                  "LitRPG": ["game lit", "gamelit"], "Romance": ["love stories"]]
    private static let languages = ["chinese": ["zh", "chinese"], "korean": ["ko", "korean"], "japanese": ["ja", "jp", "japanese"]]
    static let languageNames = [("", "Any"), ("chinese", "Chinese"), ("korean", "Korean"), ("japanese", "Japanese")]
    var isEmpty: Bool { genre.isEmpty && status.isEmpty && language.isEmpty }

    func apply(_ books: [Book]) -> [Book] {
        let names = genre.isEmpty ? [] : [genre] + (Self.aliases[genre] ?? [])
        let list = books.filter { b in
            if !names.isEmpty, !(b.genres ?? []).contains(where: { g in let g = ReadingCollection.plain(g); return names.contains { g.contains(ReadingCollection.plain($0)) } }) { return false }
            if status == "ongoing" ? !b.isOngoing : !status.isEmpty && !(b.status?.lowercased().hasPrefix(status.prefix(6)) ?? false) { return false }
            if !language.isEmpty {
                let l = b.originalLanguage?.lowercased() ?? ""
                if !(Self.languages[language] ?? []).contains(where: { l == $0 || l.hasPrefix($0 + "-") }) { return false }
            }
            return true
        }
        switch order {
        case .source: return list
        case .name: return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .chapters: return list.sorted { $0.chapters ?? 0 > $1.chapters ?? 0 }
        case .rating: return list.sorted { $0.score ?? 0 > $1.score ?? 0 }
        case .trending: return list.sorted { $0.trending ?? 0 > $1.trending ?? 0 }
        }
    }
}

struct BooksView: View {
    @State private var store = SourceStore.shared
    @State private var shelf = BookShelf.shared
    @State private var popular = Feed<Book>()
    @State private var browse = Feed<Book>()
    @State private var filter = BookFilter()
    @State private var query = ""
    @State private var shown: Book?
    @State private var page: Subpage?
    @State private var open: BookTarget?
    @AppStorage("books.shop") private var shopKey = ""
    @Environment(\.horizontalSizeClass) private var sizeClass
    enum Subpage: String, Identifiable, Hashable { case collections, shelf, search, sources; var id: String { rawValue } }

    private var shops: [BookShop] { store.on(.ebook).map { .source(BookSource(record: $0)) } + [.gutenberg] }
    private var shop: BookShop { shops.first { $0.key == shopKey } ?? shops[0] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                VStack(spacing: 14) {
                    ReadingHero(items: popular.items.filter { $0.cover != nil }.prefix(5).map(\.card), style: .book,
                                isFavorite: { shelf.favorites[$0.id] != nil },
                                favorite: { t in if let b = popular.items.first(where: { $0.id == t.id }) { shelf.toggleFavorite(b) } },
                                open: { t in shown = popular.items.first { $0.id == t.id } })
                    entries.padding(.horizontal)
                }
                if !shelf.current.isEmpty {
                    Rail(title: "Continue your bookmarks", subtitle: "Resume from your saved reading position", items: shelf.current.map(\.book)) { b in
                        let p = shelf.places[b.id]
                        Button { if let t = BookTarget.book(b) { open = t } else { shown = b } } label: {
                            ContinueCard(item: b.card, label: p?.chapterTitle ?? "", value: p?.whole ?? 0)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Details", systemImage: "info.circle") { shown = b }
                            Button("Remove from this row", systemImage: "xmark") { shelf.hide(b.id) }
                        }
                    }
                }
                if !shelf.loved.isEmpty { Rail(title: "Favorites", subtitle: "Stories you love", items: shelf.loved, card: card) }
                if !popular.items.isEmpty {
                    Rail(title: "Popular eBooks", subtitle: "Popular titles from \(shop.name)", items: Array(popular.items.prefix(20)), card: card)
                } else if let e = popular.error { SourceProblem(text: e) { await popular.load() }.padding(.horizontal) }
                browseSection
            }
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Theme.canvas)
        .navigationTitle("Books").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Search all sources", systemImage: "magnifyingglass") { page = .search }
            Button("Sources", systemImage: "square.stack.3d.up") { page = .sources }
        }
        .navigationDestination(item: $shown) { BookView(book: $0) }
        .navigationDestination(item: $page) { p in
            switch p {
            case .collections: BookCollections(shop: shop)
            case .shelf: BookShelfView()
            case .search: BookSearchView()
            case .sources: SourcesManager(media: .ebook)
            }
        }
        .fullScreenCover(item: $open) { BookReader(target: $0) }
        .task(id: shop) { let s = shop; await popular.start(s.key) { let r = try await s.browse(search: "", page: $0); return (r.books, r.more) } }
        .task(id: [shop.key, query]) {
            let s = shop, q = query.trimmingCharacters(in: .whitespaces)
            // The first page is the one the Popular row shows; HTTP and the source engine answer it once.
            if !q.isEmpty { try? await Task.sleep(for: .milliseconds(600)) }
            if !Task.isCancelled { await browse.start(s.key + "|" + q) { let r = try await s.browse(search: q, page: $0); return (r.books, r.more) } }
        }
    }

    private func card(_ b: Book) -> some View { card(b, Sizes.poster(sizeClass)) }
    private func card(_ b: Book, _ width: CGFloat) -> some View {
        Button { shown = b } label: { BookCard(book: b, width: width) }.buttonStyle(.plain)
    }
    private var entries: some View {
        let layout = sizeClass == .regular ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 10))
        return layout {
            Button { page = .collections } label: {
                EntryCard(title: "Collections", subtitle: "Prize winners, modern classics and more", covers: popular.items.dropFirst(5).compactMap(\.cover).prefix(3).map { $0 })
            }
            Button { page = .shelf } label: {
                EntryCard(title: "Shelf", subtitle: shelf.saved.isEmpty ? "Books you save, and EPUB files of your own" : "\(shelf.saved.count) books saved",
                          covers: shelf.books.compactMap(\.cover).prefix(3).map { $0 }, icon: "bookmark")
            }
        }
        .buttonStyle(.plain)
    }
    private var browseSection: some View {
        let list = filter.apply(browse.items)
        return VStack(alignment: .leading, spacing: 12) {
            RailTitle(title: "Browse eBooks", subtitle: shops.count == 1 ? "Add the eBook sources you use on the desktop with the button at the top" : nil).padding(.horizontal)
            SearchLine(prompt: "Search \(shop.name)", text: $query).padding(.horizontal)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ChoiceMenu(title: "Source", options: shops.map { ($0.key, $0.name) }, value: Binding { shop.key } set: { shopKey = $0 })
                    ChoiceMenu(title: "Genre", options: [("", "Any")] + BookFilter.genres.map { ($0, $0) }, value: $filter.genre)
                    ChoiceMenu(title: "Status", options: BookFilter.statuses.map { ($0.0, $0.1) }, value: $filter.status)
                    ChoiceMenu(title: "Language", options: BookFilter.languageNames.map { ($0.0, $0.1) }, value: $filter.language)
                    ChoiceMenu(title: "Sort", options: BookFilter.Order.allCases.map { ($0, $0.rawValue) }, value: $filter.order)
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            CoverGrid(items: list, end: { Task { await browse.load() } }) { b, w in card(b, w) }
            FeedFooter(feed: browse, isEmpty: list.isEmpty)
        }
    }
}

/// The end of a growing grid: still loading, failed, empty, or more to ask for.
struct FeedFooter<Item: Identifiable & Sendable>: View where Item.ID: Sendable {
    var feed: Feed<Item>
    var isEmpty: Bool
    var body: some View {
        Group {
            if let e = feed.error { SourceProblem(text: e) { await feed.load() } }
            else if feed.isLoading || !feed.isReady { ProgressView().frame(maxWidth: .infinity, minHeight: 60) }
            else if isEmpty {
                EmptyNote(text: feed.items.isEmpty ? "Nothing was found." : "Nothing among the titles loaded so far fits these filters.")
                if feed.more { Button("Load more") { Task { await feed.load() } }.buttonStyle(PillButton()).frame(maxWidth: .infinity).padding(.top, 8) }
            }
        }
        .padding(.horizontal)
    }
}

struct BookCard: View {
    var book: Book
    var width: CGFloat
    @State private var shelf = BookShelf.shared
    var body: some View {
        CoverCard(item: book.card, width: width, isBook: true,
                  progress: shelf.places[book.id].map { (($0.chapterProgress ?? 0) / 100, $0.whole, $0.chapterTitle) })
    }
}

/// Saved books, favourites, and files that live on this device.
private struct BookShelfView: View {
    enum Part: String, CaseIterable { case saved = "Saved", favorites = "Favorites", device = "On this device" }
    @State private var shelf = BookShelf.shared
    @State private var part = Part.saved
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var open: BookTarget?
    @State private var shown: Book?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Show", selection: $part) { ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).padding(.horizontal)
                if part == .device { device } else {
                    let list = part == .saved ? shelf.books : shelf.loved
                    if list.isEmpty {
                        EmptyNote(text: part == .saved ? "Books you bookmark will appear here." : "Books you give a heart will appear here.").padding(.horizontal)
                    }
                    CoverGrid(items: list) { b, w in
                        Button { shown = b } label: { BookCard(book: b, width: w) }.buttonStyle(.plain)
                            .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { part == .saved ? shelf.toggle(b) : shelf.toggleFavorite(b) } }
                    }
                }
            }
            .padding(.vertical)
        }
        .background(Theme.canvas)
        .navigationTitle("Shelf").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Import EPUB files", systemImage: "square.and.arrow.down") { importing = true } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.epub], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { _ = Files.importPicked(urls, into: "Books"); refresh(); part = .device }
        }
        .navigationDestination(item: $shown) { BookView(book: $0) }
        .fullScreenCover(item: $open) { BookReader(target: $0) }
        .onAppear {
            refresh()
            if shelf.saved.isEmpty, !files.isEmpty { part = .device }
        }
    }
    @ViewBuilder private var device: some View {
        if files.isEmpty { EmptyNote(text: "EPUB files you import, and classics you open, are kept here for reading without a network.").padding(.horizontal) }
        CoverGrid(items: files) { f, w in
            let known = shelf.downloads[f.lastPathComponent]
            let place = shelf.places[known?.id ?? "file:" + f.lastPathComponent]
            Button { open = .file(f, known) } label: {
                CoverCard(item: known?.card ?? ReadingTitle(id: f.path, title: f.deletingPathExtension().lastPathComponent), width: w, isBook: true,
                          progress: place.map { (($0.chapterProgress ?? 0) / 100, $0.whole, $0.chapterTitle) })
            }
            .buttonStyle(.plain)
            .contextMenu { Button("Delete the file", systemImage: "trash", role: .destructive) { try? FileManager.default.removeItem(at: f); refresh() } }
        }
        Button("Import EPUB files", systemImage: "square.and.arrow.down") { importing = true }.buttonStyle(PillButton()).frame(maxWidth: .infinity)
    }
    private func refresh() { files = Files.list("Books", extensions: ["epub"]) }
}

private struct BookCollections: View {
    var shop: BookShop
    @State private var shown: Book?
    @State private var query: Query?
    struct Query: Identifiable, Hashable { var id: String }
    var body: some View {
        CollectionsView<Book>(collections: ReadingCollection.ebook, isBook: true,
                              find: { t in ReadingCollection.match(t, in: (try? await shop.browse(search: t, page: 1).books) ?? []) { $0.title } },
                              title: \.card, open: { shown = $0 }, search: { query = Query(id: $0) })
            .navigationDestination(item: $shown) { BookView(book: $0) }
            .navigationDestination(item: $query) { BookSearchView(query: $0.id) }
    }
}

/// Asks every source at once and shows each answer as it arrives.
struct BookSearchView: View {
    @State var query = ""
    @State private var found: [(shop: BookShop, books: [Book])] = []
    @State private var waiting = 0
    @State private var shown: Book?
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                SearchLine(prompt: "Search all sources", text: $query).padding(.horizontal)
                ForEach(found, id: \.shop) { f in
                    Rail(title: f.shop.name, items: f.books) { b in
                        Button { shown = b } label: { BookCard(book: b, width: Sizes.poster(sizeClass)) }.buttonStyle(.plain)
                    }
                }
                if waiting > 0 { HStack { ProgressView(); Text("Asking \(waiting) more").foregroundStyle(Theme.muted) }.padding(.horizontal) }
                else if found.isEmpty, !query.isEmpty { EmptyNote(text: "Nothing was found.").padding(.horizontal) }
            }
            .padding(.vertical)
        }
        .background(Theme.canvas)
        .navigationTitle("Search books").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $shown) { BookView(book: $0) }
        .task(id: query) {
            found = []
            waiting = 0
            let query = query.trimmingCharacters(in: .whitespaces), shops = BookShop.all
            guard !query.isEmpty else { return }
            waiting = shops.count
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: (BookShop, [Book]).self) { group in
                var rest = shops[...]
                func add() {
                    guard let s = rest.popFirst() else { return }
                    group.addTask { (s, (try? await s.browse(search: query, page: 1).books) ?? []) }
                }
                for _ in 0..<4 { add() }
                for await (s, books) in group {
                    guard !Task.isCancelled else { break }
                    waiting -= 1
                    if !books.isEmpty { found.append((s, books)) }
                    add()
                }
            }
        }
    }
}

struct BookView: View {
    @State var book: Book
    @State private var shelf = BookShelf.shared
    @State private var chapters: [BookChapter] = []
    @State private var open: Opening?
    @State private var busy = false
    @State private var isLoading = false
    @State private var error: String?
    @State private var byAuthor: [Book] = []
    @State private var similar: [Book] = []
    @State private var shown: Book?
    @State private var searching = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    private struct Opening: Identifiable { var target: BookTarget; var chapter: Int?; var listen: Bool; var id: String { target.id } }

    private var shop: BookShop? { BookShop.of(book) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                DetailHeader(item: book.card, altTitle: book.altTitle, isOngoing: book.isOngoing, status: book.status?.capitalized, genres: Array((book.genres ?? []).prefix(8)),
                             isBook: true, empty: "No description yet.") { actions }
                if let error { SourceProblem(text: error) { await load() }.padding(.horizontal) }
                if isLoading, chapters.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                if !chapters.isEmpty {
                    let here = shelf.places[book.id]
                    ChapterSection(chapters: chapters.enumerated().map { i, c in
                        ChapterLine(id: c.id, title: c.title, volume: c.volume, isRead: i < here?.chapterIndex ?? 0, isHere: here?.chapterId == c.id)
                    }, givenNewestFirst: false) { id in present(chapter: chapters.firstIndex { $0.id == id }, listen: false) }
                }
                if !byAuthor.isEmpty { Rail(title: "More by \(book.author)", items: byAuthor, card: card) }
                if !similar.isEmpty { Rail(title: "Recommended", items: similar, card: card) }
                information
            }
            .padding(.bottom, 30)
        }
        .background(Theme.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(shelf.favorites[book.id] == nil ? "Add to favorites" : "Remove from favorites", systemImage: shelf.favorites[book.id] == nil ? "heart" : "heart.fill") { shelf.toggleFavorite(book) }
        }
        .navigationDestination(item: $shown) { BookView(book: $0) }
        .navigationDestination(isPresented: $searching) { BookSearchView(query: book.title) }
        .fullScreenCover(item: $open) { BookReader(target: $0.target, first: $0.chapter, listen: $0.listen) }
        .task { await load() }
        .task { await related() }
    }
    private func card(_ b: Book) -> some View {
        Button { shown = b } label: { BookCard(book: b, width: Sizes.poster(sizeClass)) }.buttonStyle(.plain)
    }
    @ViewBuilder private var actions: some View {
        let place = shelf.places[book.id], isSaved = shelf.saved[book.id] != nil
        VStack(alignment: .leading, spacing: 10) {
            if shop == nil { Text("The source of this book is not installed on this device.").font(.subheadline).foregroundStyle(Theme.accent) }
            Wrap(spacing: 10) {
                if shop != nil {
                    Button { start(listen: false) } label: { Label(busy ? "Opening" : place == nil ? "Read now" : "Continue", systemImage: "book") }.buttonStyle(PillButton(kind: .main)).disabled(busy)
                    Button { start(listen: true) } label: { Label("Listen", systemImage: "headphones") }.buttonStyle(PillButton()).disabled(busy)
                }
                Button { shelf.toggle(book) } label: { Label(isSaved ? "Bookmarked" : "Bookmark", systemImage: isSaved ? "bookmark.fill" : "bookmark") }.buttonStyle(PillButton())
                if BookShop.all.count > 1 { Button { searching = true } label: { Label("Other sources", systemImage: "square.stack.3d.up") }.buttonStyle(PillButton()) }
            }
            if let place {
                Text("\(place.chapterTitle)  ·  \(Int(place.bookProgress ?? 0))%").font(.caption).foregroundStyle(Theme.accent).lineLimit(1)
                ProgressLine(value: place.whole).frame(maxWidth: 360)
            }
        }
    }
    private var information: some View {
        let rows: [(String, String?)] = [
            ("Source", shop?.name), ("Author", book.author), ("Year", book.year.map(String.init)), ("Status", book.status?.capitalized),
            ("Language", book.originalLanguage.flatMap { Locale.current.localizedString(forIdentifier: $0) ?? $0 }), ("Chapters", chapters.isEmpty ? nil : String(chapters.count)),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            Text("Information").font(.title3.weight(.medium))
            VStack(spacing: 0) {
                ForEach(rows.filter { !($0.1 ?? "").isEmpty }, id: \.0) { r in
                    HStack(alignment: .top) { Text(r.0).foregroundStyle(Theme.subtle); Spacer(); Text(r.1 ?? "").multilineTextAlignment(.trailing) }
                        .font(.subheadline).padding(.horizontal, 16).padding(.vertical, 11)
                }
            }
            .background(Theme.surface.opacity(0.6), in: .rect(cornerRadius: 16)).overlay { RoundedRectangle(cornerRadius: 16).stroke(Theme.edge) }
        }
        .padding(.horizontal)
    }

    private func load() async {
        guard let shop else { return }
        error = nil
        isLoading = true
        defer { isLoading = false }
        do {
            if case .source(let s) = shop, let full = try? await s.detail(book) { book = full }
            // A classic shows its chapters once it is on the phone.
            guard let t = BookTarget.book(book) else { return }
            chapters = try await t.resolve().load()
            if chapters.isEmpty { error = "No chapters were found." }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func related() async {
        guard let shop, byAuthor.isEmpty, similar.isEmpty else { return }
        let known = Set([book.id]), author = book.author.components(separatedBy: ", ").first ?? ""
        async let popular = try? shop.browse(search: "", page: 1).books
        if !author.isEmpty {
            let found = (try? await shop.browse(search: author, page: 1).books) ?? []
            byAuthor = Array(found.filter { !known.contains($0.id) && $0.author.localizedCaseInsensitiveContains(author) }.prefix(15))
        }
        let mine = Set(book.genres ?? []), skip = known.union(byAuthor.map(\.id))
        let rest = ((await popular) ?? []).filter { !skip.contains($0.id) }
        // Titles that share a genre first, in the order the source ranks them.
        similar = Array((rest.filter { !mine.isDisjoint(with: $0.genres ?? []) } + rest.filter { mine.isDisjoint(with: $0.genres ?? []) }).prefix(15))
    }
    private func present(chapter: Int?, listen: Bool) {
        guard let t = BookTarget.book(book) else { return }
        shelf.opening(book)
        open = Opening(target: t, chapter: chapter, listen: listen)
    }
    private func start(listen: Bool) {
        if case .source = shop { present(chapter: nil, listen: listen); return }
        busy = true
        error = nil
        Task {
            do {
                try await download()
                present(chapter: nil, listen: listen)
                if chapters.isEmpty { await load() }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    private func download() async throws {
        let file = BookTarget.file(book)
        guard !FileManager.default.fileExists(atPath: file.path), let item = book.parts?.item else { return }
        let link: URL
        if let e = book.epub { link = e } else { link = try await Gutendex.epub(item) }
        let d = try await HTTP.get(link, timeout: 90)
        _ = try ZipArchive(data: d)
        try d.write(to: file, options: .atomic)
        shelf.downloaded(book, as: file.lastPathComponent)
    }
}
