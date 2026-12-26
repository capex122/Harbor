import SwiftUI
import UniformTypeIdentifiers

struct MangaHomeView: View {
    @State private var server = Suwayomi.saved
    @State private var library: [Manga] = []
    @State private var sources: [MangaSource] = []
    @State private var files: [URL] = []
    @State private var error: String?
    @State private var connecting = false
    @State private var importing = false

    var body: some View {
        List {
            Section("On this device") {
                ForEach(files, id: \.self) { f in
                    NavigationLink(f.deletingPathExtension().lastPathComponent) { ComicFileView(file: f) }
                        .swipeActions { Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: f); refreshFiles() } }
                }
                Button("Import CBZ files", systemImage: "square.and.arrow.down") { importing = true }
            }
            .listRowBackground(Theme.surface)
            if let server {
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.accent).listRowBackground(Theme.surface) }
                if !library.isEmpty {
                    Section("Library") { ForEach(library) { m in NavigationLink { MangaView(server: server, manga: m) } label: { MangaRow(manga: m, server: server) } } }
                        .listRowBackground(Theme.surface)
                }
                Section("Sources") {
                    ForEach(sources) { s in
                        NavigationLink { MangaBrowseView(server: server, source: s) } label: { LabeledContent(s.name, value: s.lang.uppercased()) }
                    }
                    if sources.isEmpty, error == nil { ProgressView() }
                    Button("Disconnect server", role: .destructive) { Suwayomi.save(nil); self.server = nil; library = []; sources = [] }
                }
                .listRowBackground(Theme.surface)
            } else {
                Section {
                    Button("Connect a Suwayomi server", systemImage: "server.rack") { connecting = true }
                } footer: { Text("Suwayomi is the free manga server that Harbor uses on the desktop. Run it on your computer to read its library and sources here.") }
                    .listRowBackground(Theme.surface)
            }
        }
        .harborList()
        .navigationTitle("Manga").navigationBarTitleDisplayMode(.inline)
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
                sources = try await server.sources()
                library = try await server.library()
            } catch { self.error = error.localizedDescription }
        }
    }
    private func refreshFiles() { files = Files.list("Comics", extensions: ["cbz", "zip"]) }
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
    var manga: Manga
    var server: Suwayomi
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: manga.thumbnail, side: 72, headers: server.headers, placeholder: "book").frame(width: 48, height: 72).clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(manga.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let a = manga.author { Text(a).font(.caption).foregroundStyle(Theme.muted) }
            }
        }
    }
}

private struct MangaBrowseView: View {
    var server: Suwayomi
    var source: MangaSource
    @State private var query = ""
    @State private var items: [Manga] = []
    @State private var page = 0
    @State private var more = true
    @State private var isLoading = false
    @State private var error: String?
    var body: some View {
        List {
            ForEach(items) { m in
                NavigationLink { MangaView(server: server, manga: m) } label: { MangaRow(manga: m, server: server) }
                    .listRowBackground(Theme.surface)
                    .onAppear { if m.id == items.last?.id { Task { await load() } } }
            }
            if let error { Text(error).foregroundStyle(Theme.accent).listRowBackground(Color.clear) }
            else if isLoading { ProgressView().listRowBackground(Color.clear) }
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
            let r = try await server.browse(source, search: q, page: page + 1)
            guard q == query else { return }
            page += 1
            let known = Set(items.map(\.id))
            items += r.items.filter { !known.contains($0.id) }
            more = r.more
        } catch { if q == query { self.error = error.localizedDescription } }
        isLoading = false
    }
}

private struct MangaView: View {
    var server: Suwayomi
    @State var manga: Manga
    @State private var chapters: [MangaChapter] = []
    @State private var error: String?
    @State private var open: MangaChapter?
    var body: some View {
        List {
            Section {
                MangaRow(manga: manga, server: server)
                if let s = manga.summary { Text(s).font(.subheadline).foregroundStyle(Theme.muted) }
                if let next = chapters.last(where: { !$0.isRead }) {
                    Button(next.lastPage > 0 ? "Continue \(next.title)" : "Read \(next.title)") { open = next }.buttonStyle(PrimaryButton())
                }
            }
            .listRowBackground(Color.clear)
            Section("Chapters") {
                if let error { Text(error).foregroundStyle(Theme.accent) } else if chapters.isEmpty { ProgressView() }
                ForEach(chapters) { c in
                    Button { open = c } label: {
                        HStack { Text(c.title).foregroundStyle(c.isRead ? Theme.muted : Theme.ink); Spacer(); if c.isRead { Image(systemName: "checkmark").foregroundStyle(Theme.muted) } }
                    }
                }
            }
            .listRowBackground(Theme.surface)
        }
        .harborList()
        .navigationTitle(manga.title).navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $open, onDismiss: { Task { await load() } }) { c in ChapterLoader(server: server, chapter: c) }
        .task {
            if let full = try? await server.details(manga) { manga = full }
            await load()
        }
    }
    private func load() async {
        do { chapters = try await server.chapters(manga); error = chapters.isEmpty ? "No chapters were found." : nil } catch { self.error = error.localizedDescription }
    }
}

private struct ChapterLoader: View {
    var server: Suwayomi
    var chapter: MangaChapter
    @State private var pages: [ComicPage] = []
    @State private var error: String?
    var body: some View {
        if pages.isEmpty {
            LoadingCover(error: error).task {
                do {
                    let urls = try await server.pages(chapter)
                    pages = urls.enumerated().map { .init(id: $0.offset, source: .remote($0.element, server.headers)) }
                    if pages.isEmpty { error = "This chapter has no pages." }
                } catch { self.error = error.localizedDescription }
            }
        } else {
            ComicReader(title: chapter.title, pages: pages, start: chapter.isRead ? 0 : chapter.lastPage) { p in
                Task { await server.report(chapter.id, page: p, read: p >= pages.count - 1) }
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
