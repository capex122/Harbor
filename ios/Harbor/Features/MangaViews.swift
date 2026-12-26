import SwiftUI
import UniformTypeIdentifiers

struct MangaHomeView: View {
    @State private var store = SourceStore.shared
    @State private var shelf = MangaShelf.shared
    @State private var server = Suwayomi.saved
    @State private var library: [Manga] = []
    @State private var remote: [MangaSource] = []
    @State private var files: [URL] = []
    @State private var error: String?
    @State private var connecting = false
    @State private var importing = false
    @State private var query = ""

    private var sources: [MangaSource] { store.on(.manga).map(MangaSource.script) + remote }

    var body: some View {
        List {
            if !query.isEmpty { SourceSearch(query: query, sources: sources) } else { home }
        }
        .harborList()
        .navigationTitle("Manga").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search all sources")
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "cbz") ?? .zip, .zip], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { _ = Files.importPicked(urls, into: "Comics"); refreshFiles() }
        }
        .sheet(isPresented: $connecting) {
            ServerForm(title: "Suwayomi", placeholder: "http://192.168.1.20:4567", needsLogin: false) { base, user, pass in
                let s = Suwayomi(base: base, user: user, password: pass)
                _ = try await s.sources()
                Suwayomi.save(s)
                server = s
            }
        }
        .task(id: server?.base) {
            refreshFiles()
            guard let server else { return }
            do {
                error = nil
                remote = try await server.sources()
                library = try await server.library()
            } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var home: some View {
        if !shelf.progress.isEmpty {
            Section("Continue reading") {
                ForEach(shelf.recent.prefix(6), id: \.id) { p in
                    MangaLink(id: p.id, source: p.sourceId, title: p.title, cover: p.cover, note: p.chapterLabel)
                }
            }
            .listRowBackground(Theme.surface)
        }
        if !shelf.favorites.isEmpty {
            Section("Favorites") {
                ForEach(shelf.loved, id: \.id) { f in MangaLink(id: f.id, source: f.sourceId, title: f.title, cover: f.cover, note: nil) }
            }
            .listRowBackground(Theme.surface)
        }
        Section {
            ForEach(store.on(.manga), id: \.key) { r in
                NavigationLink { MangaBrowseView(source: .script(r)) } label: { SourceLabel(name: r.name, icon: r.icon, lang: r.lang) }
            }
            NavigationLink { SourcesManager(media: .manga) } label: { Label("Add or manage sources", systemImage: "plus") }
        } header: { Text("Sources") } footer: {
            if store.on(.manga).isEmpty {
                Text("Works with the same sources as Harbor on the desktop: Harbor and Mangayomi repositories, website configs and Suwayomi. Harbor itself comes without any. Sign in to your Harbor account in Settings to bring yours along.")
            }
        }
        .listRowBackground(Theme.surface)
        if server != nil {
            Section("Suwayomi server") {
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.accent) }
                ForEach(library, id: \.key) { m in MangaLink(manga: m) }
                ForEach(remote) { s in NavigationLink { MangaBrowseView(source: s) } label: { SourceLabel(name: s.name, icon: nil, lang: s.lang) } }
                if remote.isEmpty, error == nil { ProgressView() }
                Button("Disconnect server", role: .destructive) { Suwayomi.save(nil); server = nil; library = []; remote = [] }
            }
            .listRowBackground(Theme.surface)
        } else {
            Section {
                Button("Connect a Suwayomi server", systemImage: "server.rack") { connecting = true }
            } footer: { Text("Optional. Needed for Tachiyomi and Mihon sources, which are Android apps and cannot run on an iPhone.") }
                .listRowBackground(Theme.surface)
        }
        Section("On this device") {
            ForEach(files, id: \.self) { f in
                NavigationLink(f.deletingPathExtension().lastPathComponent) { ComicFileView(file: f) }
                    .swipeActions { Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: f); refreshFiles() } }
            }
            Button("Import CBZ files", systemImage: "square.and.arrow.down") { importing = true }
        }
        .listRowBackground(Theme.surface)
    }
    private func refreshFiles() { files = Files.list("Comics", extensions: ["cbz", "zip"]) }
}

/// Opens a title from a list, or says which source is missing.
private struct MangaLink: View {
    var manga: Manga?
    var title: String
    var note: String?
    init(manga: Manga) { self.manga = manga; title = manga.title; note = manga.author }
    init(id: String, source: String?, title: String, cover: String?, note: String?) {
        self.title = title
        self.note = note
        manga = MangaID.split(id, source).map { Manga(id: $0.id, source: $0.source, title: title, cover: cover) }
    }
    var body: some View {
        if let manga, let source = MangaSource.find(manga.source) {
            NavigationLink { MangaView(source: source, manga: manga) } label: { MangaRow(title: title, note: note, cover: manga.cover, headers: source.headers) }
        } else {
            MangaRow(title: title, note: "Its source is not installed on this device", cover: manga?.cover, headers: [:]).opacity(0.6)
        }
    }
}

struct SourceLabel: View {
    var name: String
    var icon: String?
    var lang: String?
    var body: some View {
        HStack(spacing: 10) {
            RemoteImage(icon, side: 26, placeholder: "square.stack").frame(width: 26, height: 26).clipShape(.rect(cornerRadius: 6))
            Text(name).lineLimit(1)
            Spacer(minLength: 8)
            if let lang, !lang.isEmpty { Text(lang.uppercased()).font(.caption).foregroundStyle(Theme.muted) }
        }
    }
}

/// Asks every source at once and shows each answer as it arrives.
private struct SourceSearch: View {
    var query: String
    var sources: [MangaSource]
    @State private var found: [(source: MangaSource, items: [Manga])] = []
    @State private var waiting = 0
    var body: some View {
        Group {
            ForEach(found, id: \.source.id) { f in
                Section(f.source.name) {
                    ForEach(f.items.prefix(5), id: \.key) { m in
                        NavigationLink { MangaView(source: f.source, manga: m) } label: { MangaRow(title: m.title, note: m.author, cover: m.cover, headers: f.source.headers) }
                    }
                    if f.items.count > 5 { NavigationLink("More from \(f.source.name)") { MangaBrowseView(source: f.source, query: query) } }
                }
                .listRowBackground(Theme.surface)
            }
            if waiting > 0 { HStack { ProgressView(); Text("Asking \(waiting) more").foregroundStyle(Theme.muted) }.listRowBackground(Color.clear) }
            else if sources.isEmpty { Text("Add a source first.").foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
            else if found.isEmpty { Text("Nothing was found.").foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
        }
        .task(id: query) {
            waiting = sources.count
            found = []
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let query = query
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

/// Address and login for a server the user runs. Nothing is saved until the server has answered.
struct ServerForm: View {
    var title: String
    var placeholder: String
    var needsLogin: Bool
    var connect: @MainActor (String, String, String) async throws -> Void
    @State private var base = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var error: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField(placeholder, text: $base).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField(needsLogin ? "Username" : "Username (if set)", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(needsLogin ? "Password" : "Password (if set)", text: $pass)
                if let error { Text(error).foregroundStyle(Theme.accent) }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Connecting" : "Connect") {
                        busy = true
                        error = nil
                        var b = base.trimmingCharacters(in: .whitespaces)
                        if !b.lowercased().hasPrefix("http") { b = "http://" + b }
                        while b.hasSuffix("/") { b.removeLast() }
                        Task {
                            do { try await connect(b, user, pass); dismiss() } catch { self.error = error.localizedDescription }
                            busy = false
                        }
                    }
                    .disabled(busy || base.isEmpty || (needsLogin && user.isEmpty))
                }
            }
        }
    }
}

private struct MangaRow: View {
    var title: String
    var note: String?
    var cover: String?
    var headers: [String: String]
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: cover.flatMap(URL.init(string:)), side: 72, headers: headers, placeholder: "book").frame(width: 48, height: 72).clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let note { Text(note).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
            }
        }
    }
}

struct MangaBrowseView: View {
    var source: MangaSource
    @State var query = ""
    @State private var items: [Manga] = []
    @State private var page = 0
    @State private var more = true
    @State private var isLoading = false
    @State private var error: String?
    var body: some View {
        List {
            ForEach(items, id: \.key) { m in
                NavigationLink { MangaView(source: source, manga: m) } label: { MangaRow(title: m.title, note: m.author, cover: m.cover, headers: source.headers) }
                    .listRowBackground(Theme.surface)
                    .onAppear { if m.key == items.last?.key { Task { await load() } } }
            }
            if let error { SourceProblem(text: error) { await load() }.listRowBackground(Color.clear) }
            else if isLoading { ProgressView().listRowBackground(Color.clear) }
            else if items.isEmpty { Text("Nothing was found.").foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
        }
        .harborList()
        .navigationTitle(source.name).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query)
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            items = []; page = 0; more = true; isLoading = false
            await load()
        }
    }
    private func load() async {
        guard !isLoading, more else { return }
        isLoading = true
        error = nil
        let q = query
        do {
            let r = try await source.browse(search: q, page: page + 1)
            guard q == query else { return }
            page += 1
            let known = Set(items.map(\.key))
            let new = r.items.filter { !known.contains($0.key) }
            items += new
            // Some sources answer every page with the first one.
            more = r.more && !new.isEmpty
        } catch { if q == query, !Task.isCancelled { self.error = error.localizedDescription } }
        isLoading = false
    }
}

struct MangaView: View {
    var source: MangaSource
    @State var manga: Manga
    @State private var shelf = MangaShelf.shared
    @State private var chapters: [MangaChapter] = []
    @State private var error: String?
    @State private var open: MangaChapter?

    private var place: MangaProgress? { shelf.progress[manga.id] }
    private func isRead(_ c: MangaChapter) -> Bool { c.isRead || shelf.read[manga.id]?.contains(c.id) == true }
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
        List {
            Section {
                MangaRow(title: manga.title, note: manga.author, cover: manga.cover, headers: source.headers)
                if let next {
                    Button(start(next) > 0 ? "Continue \(next.title)" : "Read \(next.title)") { open = next }.buttonStyle(PrimaryButton())
                }
                if let s = manga.summary, !s.isEmpty { Text(s).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            .listRowBackground(Color.clear)
            Section("Chapters") {
                if let error { SourceProblem(text: error) { await load() } } else if chapters.isEmpty { ProgressView() }
                ForEach(chapters) { c in
                    Button { open = c } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).foregroundStyle(isRead(c) ? Theme.muted : Theme.ink)
                                if let g = c.group { Text(g).font(.caption).foregroundStyle(Theme.muted) }
                            }
                            Spacer()
                            if isRead(c) { Image(systemName: "checkmark").foregroundStyle(Theme.muted).accessibilityLabel("Read") }
                        }
                    }
                }
            }
            .listRowBackground(Theme.surface)
        }
        .harborList()
        .navigationTitle(manga.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(shelf.favorites[manga.id] == nil ? "Add to favorites" : "Remove from favorites",
                   systemImage: shelf.favorites[manga.id] == nil ? "heart" : "heart.fill") { shelf.toggleFavorite(manga) }
        }
        .fullScreenCover(item: $open, onDismiss: { if case .server = source { Task { await load() } } }) { c in
            ChapterLoader(source: source, manga: manga, chapter: c, start: start(c))
        }
        .task {
            if let full = try? await source.detail(manga) { manga = full }
            await load()
        }
    }
    private func load() async {
        do {
            error = nil
            chapters = try await source.chapters(manga)
            if chapters.isEmpty { error = "No chapters were found." }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct ChapterLoader: View {
    var source: MangaSource
    var manga: Manga
    var chapter: MangaChapter
    var start: Int
    @State private var pages: [ComicPage] = []
    @State private var error: String?
    var body: some View {
        if pages.isEmpty {
            LoadingCover(error: error).task {
                do {
                    let found = try await source.pages(chapter)
                    pages = found.enumerated().map { .init(id: $0.offset, source: .remote($0.element.url, $0.element.headers)) }
                    if pages.isEmpty { error = "This chapter has no pages." }
                } catch { self.error = error.localizedDescription }
            }
        } else {
            ComicReader(title: chapter.title, pages: pages, start: start) { p in
                MangaShelf.shared.record(manga, chapter, page: p, of: pages.count)
                if case .server(let s, _, _, _) = source, let id = chapter.serverId {
                    Task { await s.report(id, page: p, read: p >= pages.count - 1) }
                }
            }
        }
    }
}

private struct LoadingCover: View {
    var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            Group { if let error { Text(error).padding() } else { ProgressView() } }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).padding().frame(minWidth: 44, minHeight: 44)
        }
    }
}

private struct ComicFileView: View {
    var file: URL
    @State private var pages: [ComicPage] = []
    @State private var error: String?
    private var key: String { "comic.\(file.lastPathComponent)" }
    var body: some View {
        Group {
            if pages.isEmpty { if let error { Message(title: "Cannot open", icon: "exclamationmark.triangle", text: error) } else { ProgressView() } }
            else { ComicReader(title: file.deletingPathExtension().lastPathComponent, pages: pages, start: UserDefaults.standard.integer(forKey: key)) { UserDefaults.standard.set($0, forKey: key) } }
        }
        .task {
            do {
                let file = file
                let zip = try await Task.detached { try ZipArchive(url: file) }.value
                pages = zip.images.enumerated().map { .init(id: $0.offset, source: .zip(zip, $0.element)) }
                if pages.isEmpty { error = "There are no pictures in this file." }
            } catch { self.error = error.localizedDescription }
        }
        .toolbar(error == nil ? .hidden : .visible, for: .navigationBar, .tabBar)
    }
}

struct ComicPage: Identifiable {
    enum Source { case remote(URL, [String: String]), zip(ZipArchive, ZipArchive.Entry) }
    var id: Int
    var source: Source
    func image() async -> UIImage? {
        switch source {
        case .remote(let u, let h): return await ImageStore.shared.image(u, maxPixel: 2400, headers: h)
        case .zip(let z, let e): return await Task.detached { (try? z.read(e)).flatMap { ImageStore.decode($0, maxPixel: 2400) } }.value
        }
    }
}

private struct ComicReader: View {
    enum Mode: String, CaseIterable { case rtl = "Right to left", ltr = "Left to right", vertical = "Vertical" }
    var title: String
    var pages: [ComicPage]
    var start: Int
    var turned: (Int) -> Void
    @AppStorage("comic.mode") private var mode = Mode.rtl
    @State private var page: Int?
    @State private var bars = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black
            ScrollView(mode == .vertical ? .vertical : .horizontal) {
                if mode == .vertical {
                    LazyVStack(spacing: 0) { ForEach(pages) { PageView(page: $0, zooms: false) } }.scrollTargetLayout()
                } else {
                    LazyHStack(spacing: 0) {
                        ForEach(pages) { PageView(page: $0, zooms: true).containerRelativeFrame([.horizontal, .vertical]) }
                    }
                    .scrollTargetLayout()
                }
            }
            .scrollTargetBehavior(PageOrFree(paged: mode != .vertical))
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .environment(\.layoutDirection, mode == .rtl ? .rightToLeft : .leftToRight)
            .id(mode)
            .onTapGesture { bars.toggle() }
            if bars { overlay }
        }
        .ignoresSafeArea()
        .statusBarHidden(!bars)
        .persistentSystemOverlays(bars ? .automatic : .hidden)
        .onAppear { page = min(max(0, start), pages.count - 1) }
        .onChange(of: page) { _, p in if let p { turned(p) } }
    }

    private var overlay: some View {
        VStack {
            HStack {
                Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                Menu("Reading mode", systemImage: "book.pages") { Picker("Reading mode", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } } }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
            .padding(.horizontal, 8).background(.black.opacity(0.75))
            Spacer()
            Text("\((page ?? 0) + 1) of \(pages.count)").font(.footnote.monospacedDigit()).padding(8).background(.black.opacity(0.75), in: .capsule)
        }
        .foregroundStyle(.white)
        .safeAreaPadding()
    }
    private struct PageOrFree: ScrollTargetBehavior {
        var paged: Bool
        func updateTarget(_ t: inout ScrollTarget, context: TargetContext) { if paged { PagingScrollTargetBehavior().updateTarget(&t, context: context) } }
    }
}

private struct PageView: View {
    var page: ComicPage
    var zooms: Bool
    @State private var image: UIImage?
    @State private var ratio: CGFloat = 0.7
    @State private var failed = false
    var body: some View {
        Group {
            if let image { if zooms { ZoomImage(image: image) } else { Image(uiImage: image).resizable() } }
            else if failed { Label("Page could not be loaded", systemImage: "exclamationmark.triangle").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .aspectRatio(zooms ? nil : ratio, contentMode: .fit)
        .accessibilityLabel("Page \(page.id + 1)")
        .task {
            image = await page.image()
            if let s = image?.size, s.height > 0 { ratio = s.width / s.height }
            failed = image == nil && !Task.isCancelled
        }
        // A long chapter would otherwise hold every page in memory; the measured ratio keeps its place.
        .onDisappear { image = nil }
    }
}

private struct ZoomImage: UIViewRepresentable {
    var image: UIImage
    final class ScrollView: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            maximumZoomScale = 4
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
            let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            if zoomScale == 1, picture.frame.size != bounds.size { picture.frame = CGRect(origin: .zero, size: bounds.size); contentSize = bounds.size }
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
            if zoomScale > 1 { return setZoomScale(1, animated: true) }
            let p = g.location(in: picture), s = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height), animated: true)
        }
    }
    func makeUIView(context: Context) -> ScrollView { ScrollView() }
    func updateUIView(_ v: ScrollView, context: Context) { v.picture.image = image }
}
