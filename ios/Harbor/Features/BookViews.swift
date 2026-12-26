import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// A place to browse for books.
enum BookShop: Hashable {
    case gutenberg, source(BookSource)
    var name: String { switch self { case .gutenberg: "Project Gutenberg"; case .source(let s): s.name } }
    func browse(search: String, page: Int) async throws -> (books: [Book], more: Bool) {
        switch self {
        case .gutenberg: try await Gutendex.books(search: search, page: page)
        case .source(let s): try await s.browse(search: search, page: page)
        }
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

struct BooksView: View {
    @State private var store = SourceStore.shared
    @State private var shelf = BookShelf.shared
    @State private var files: [URL] = []
    @State private var query = ""
    @State private var importing = false
    @State private var open: BookTarget?

    var body: some View {
        List {
            if query.isEmpty { home } else {
                BookSearch(query: query, shops: store.on(.ebook).map { .source(BookSource(record: $0)) } + [.gutenberg])
            }
        }
        .harborList()
        .navigationTitle("Books").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search all sources")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.epub], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { _ = Files.importPicked(urls, into: "Books"); refresh() }
        }
        .fullScreenCover(item: $open) { BookReader(target: $0) }
        .onAppear(perform: refresh)
    }

    @ViewBuilder private var home: some View {
        if !shelf.saved.isEmpty {
            Section("My books") {
                ForEach(shelf.books) { b in
                    NavigationLink { BookView(book: b) } label: { BookRow(book: b, note: shelf.places[b.id]?.chapterTitle) }
                        .swipeActions { Button("Remove", role: .destructive) { shelf.toggle(b) } }
                }
            }
            .listRowBackground(Theme.surface)
        }
        Section("On this device") {
            ForEach(files, id: \.self) { f in
                Button { open = .file(f, shelf.downloads[f.lastPathComponent]) } label: { Label(f.deletingPathExtension().lastPathComponent, systemImage: "book") }
                    .swipeActions { Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: f); refresh() } }
            }
            Button("Import EPUB files", systemImage: "square.and.arrow.down") { importing = true }
        }
        .listRowBackground(Theme.surface)
        Section {
            ForEach(store.on(.ebook), id: \.key) { r in
                NavigationLink { BookBrowseView(shop: .source(BookSource(record: r))) } label: { SourceLabel(name: r.name, icon: r.icon, lang: r.lang) }
            }
            NavigationLink { SourcesManager(media: .ebook) } label: { Label("Add or manage sources", systemImage: "plus") }
        } header: { Text("Sources") } footer: {
            if store.on(.ebook).isEmpty {
                Text("Works with the same eBook sources as Harbor on the desktop. Sign in to your Harbor account in Settings to bring yours along.")
            }
        }
        .listRowBackground(Theme.surface)
        Section("Free classics from Project Gutenberg") { BookList(shop: .gutenberg, query: "") }.listRowBackground(Theme.surface)
    }
    private func refresh() { files = Files.list("Books", extensions: ["epub"]) }
}

private struct BookBrowseView: View {
    var shop: BookShop
    @State var query = ""
    var body: some View {
        List { BookList(shop: shop, query: query).listRowBackground(Theme.surface) }
            .harborList()
            .searchable(text: $query)
            .navigationTitle(shop.name).navigationBarTitleDisplayMode(.inline)
    }
}

/// Rows of one shop, loaded further while scrolling.
private struct BookList: View {
    var shop: BookShop
    var query: String
    @State private var books: [Book] = []
    @State private var page = 0
    @State private var more = true
    @State private var isLoading = false
    @State private var error: String?
    var body: some View {
        Group {
            ForEach(books) { b in
                NavigationLink { BookView(book: b) } label: { BookRow(book: b) }
                    .onAppear { if b.id == books.last?.id { Task { await load() } } }
            }
            if let error { SourceProblem(text: error) { await load() } }
            else if isLoading || page == 0 { ProgressView() }
            else if books.isEmpty { Text("Nothing was found.").foregroundStyle(Theme.muted) }
        }
        .task(id: query) {
            guard books.isEmpty || !query.isEmpty || page == 0 else { return }
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            books = []; page = 0; more = true; isLoading = false
            await load()
        }
    }
    private func load() async {
        guard !isLoading, more else { return }
        isLoading = true
        error = nil
        let q = query
        do {
            let r = try await shop.browse(search: q, page: page + 1)
            guard q == query else { return }
            page += 1
            let known = Set(books.map(\.id))
            let new = r.books.filter { !known.contains($0.id) }
            books += new
            more = r.more && !new.isEmpty
        } catch { if q == query, !Task.isCancelled { self.error = error.localizedDescription } }
        isLoading = false
    }
}

private struct BookSearch: View {
    var query: String
    var shops: [BookShop]
    @State private var found: [(shop: BookShop, books: [Book])] = []
    @State private var waiting = 0
    var body: some View {
        Group {
            ForEach(found, id: \.shop) { f in
                Section(f.shop.name) {
                    ForEach(f.books.prefix(5)) { b in NavigationLink { BookView(book: b) } label: { BookRow(book: b) } }
                    if f.books.count > 5 { NavigationLink("More from \(f.shop.name)") { BookBrowseView(shop: f.shop, query: query) } }
                }
                .listRowBackground(Theme.surface)
            }
            if waiting > 0 { HStack { ProgressView(); Text("Asking \(waiting) more").foregroundStyle(Theme.muted) }.listRowBackground(Color.clear) }
            else if found.isEmpty { Text("Nothing was found.").foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
        }
        .task(id: query) {
            waiting = shops.count
            found = []
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let query = query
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

private struct BookRow: View {
    var book: Book
    var note: String?
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: book.cover, side: 72, placeholder: "book").frame(width: 48, height: 72).clipShape(.rect(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if !book.author.isEmpty { Text(book.author).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                if let note { Text(note).font(.caption).foregroundStyle(Theme.accent).lineLimit(1) }
            }
        }
    }
}

private struct BookView: View {
    @State var book: Book
    @State private var shelf = BookShelf.shared
    @State private var chapters: [BookChapter] = []
    @State private var open: Opening?
    @State private var busy = false
    @State private var error: String?
    private struct Opening: Identifiable { var target: BookTarget; var chapter: Int?; var listen: Bool; var id: String { target.id } }

    private var source: BookSource? { book.parts.flatMap { BookSource.find($0.provider) } }
    private var isGutenberg: Bool { book.parts?.provider == Gutendex.provider }

    var body: some View {
        List {
            VStack(spacing: 14) {
                RemoteImage(url: book.cover, side: 230, mode: .fit, placeholder: "book").frame(height: 230)
                Text(book.title).font(.title3.bold()).multilineTextAlignment(.center)
                if !book.author.isEmpty { Text(book.author).foregroundStyle(Theme.muted) }
                if source != nil || isGutenberg {
                    HStack {
                        Button(busy ? "Opening" : shelf.places[book.id] == nil ? "Read" : "Continue") { start(listen: false) }.buttonStyle(PrimaryButton())
                        Button { start(listen: true) } label: { Label("Listen", systemImage: "headphones") }.buttonStyle(PrimaryButton())
                    }
                    .disabled(busy)
                    if let p = shelf.places[book.id] { Text(p.chapterTitle).font(.caption).foregroundStyle(Theme.muted) }
                } else {
                    Text("The source of this book is not installed on this device.").foregroundStyle(Theme.accent)
                }
                if let error { SourceProblem(text: error) { await load() } }
                if let s = book.summary { Text(s).foregroundStyle(Theme.ink.opacity(0.85)).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            if source != nil {
                Section("Chapters") {
                    if chapters.isEmpty, error == nil { ProgressView() }
                    ForEach(Array(chapters.enumerated()), id: \.element.id) { i, c in
                        Button { present(chapter: i, listen: false) } label: {
                            HStack {
                                Text(c.title).foregroundStyle(Theme.ink)
                                Spacer()
                                if shelf.places[book.id]?.chapterId == c.id { Image(systemName: "bookmark.fill").foregroundStyle(Theme.accent).accessibilityLabel("You are here") }
                            }
                        }
                    }
                }
                .listRowBackground(Theme.surface)
            }
        }
        .harborList()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(shelf.saved[book.id] == nil ? "Add to my books" : "Remove from my books",
                   systemImage: shelf.saved[book.id] == nil ? "bookmark" : "bookmark.fill") { shelf.toggle(book) }
        }
        .fullScreenCover(item: $open) { BookReader(target: $0.target, first: $0.chapter, listen: $0.listen) }
        .task { await load() }
    }
    private func load() async {
        guard let source else { return }
        error = nil
        do {
            if let full = try? await source.detail(book) { book = full }
            chapters = try await source.chapters(book)
            if chapters.isEmpty { error = "No chapters were found." }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func present(chapter: Int?, listen: Bool) {
        if let t = BookTarget.book(book) { open = Opening(target: t, chapter: chapter, listen: listen) }
    }
    private func start(listen: Bool) {
        if source != nil { present(chapter: nil, listen: listen); return }
        busy = true
        error = nil
        Task {
            do { try await download(); present(chapter: nil, listen: listen) } catch { self.error = error.localizedDescription }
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

struct BookReader: View {
    var target: BookTarget
    /// A chapter the user picked; otherwise the reader opens where the user stopped.
    var first: Int?
    var listen = false
    @State private var book: ReadableBook?
    @State private var chapters: [BookChapter] = []
    @State private var content: BookContent?
    @State private var error: String?
    @State private var chapter = 0
    @State private var fraction = 0.0
    @State private var contents = false
    @State private var voices = false
    @State private var narrator = Narrator.shared
    @AppStorage("book.size") private var size = 110
    @AppStorage("book.paper") private var paper = Paper.black
    @Environment(\.dismiss) private var dismiss
    enum Paper: String, CaseIterable {
        case black = "Black", sepia = "Sepia", white = "White"
        var css: (back: String, text: String, now: String) {
            switch self {
            case .black: ("#000", "#d8d8d8", "#4a3418"); case .sepia: ("#f4ecd8", "#3b2f1e", "#e8cf9f"); case .white: ("#fff", "#111", "#ffe3bd")
            }
        }
    }
    private var isListening: Bool { narrator.isActive && narrator.book?.id == book?.id && book != nil }
    private var spoken: String? {
        isListening && narrator.chapter == chapter && narrator.paragraphs.indices.contains(narrator.line) ? narrator.paragraphs[narrator.line] : nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if let error { SourceProblem(text: error) { await load() }.padding() }
                else if let content, let book {
                    BookPage(content: content, root: book.root, start: fraction, size: size, paper: paper, spoken: spoken) { save($0) }
                        jump: { path in if case .page = content, let i = chapters.firstIndex(where: { ($0.id as NSString).lastPathComponent.hasPrefix(path) }) { go(i) } }
                        .id(chapter)
                        .ignoresSafeArea(edges: .horizontal)
                }
                else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .navigationTitle(chapters.indices.contains(chapter) ? chapters[chapter].title : "").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) { if isListening { NarratorControls(narrator: narrator) { voices = true } } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !isListening { Button("Listen", systemImage: "headphones", action: startListening).disabled(content == nil) }
                    Menu("Text", systemImage: "textformat.size") {
                        ControlGroup {
                            Button("Smaller", systemImage: "textformat.size.smaller") { size = max(70, size - 10) }
                            Button("Larger", systemImage: "textformat.size.larger") { size = min(220, size + 10) }
                        }
                        Picker("Page", selection: $paper) { ForEach(Paper.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Previous", systemImage: "chevron.left") { go(chapter - 1) }.disabled(chapter == 0)
                    Spacer()
                    Button("Contents") { contents = true }.disabled(chapters.isEmpty)
                    Spacer()
                    Button("Next", systemImage: "chevron.right") { go(chapter + 1) }.disabled(chapter + 1 >= chapters.count)
                }
            }
            .sheet(isPresented: $contents) {
                NavigationStack {
                    List(Array(chapters.enumerated()), id: \.offset) { i, c in
                        Button { go(i); contents = false } label: { Text(c.title).fontWeight(i == chapter ? .bold : .regular) }
                    }
                    .navigationTitle("Contents").navigationBarTitleDisplayMode(.inline)
                }
            }
            .sheet(isPresented: $voices) { VoiceSettings().presentationDetents([.medium, .large]) }
        }
        .onChange(of: narrator.chapter) { _, i in
            if isListening, i != chapter { fraction = 0; chapter = i; Task { await show() } }
        }
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            let b = try await target.resolve()
            chapters = try await b.load()
            guard !chapters.isEmpty else { error = "This book has no chapters."; return }
            book = b
            if isListening { chapter = narrator.chapter } else if let first { chapter = min(first, chapters.count - 1) } else { restore(b) }
            await show()
            if listen, !isListening { startListening() }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func restore(_ b: ReadableBook) {
        struct Old: Decodable { var chapter: Int; var fraction: Double }
        if let p = BookShelf.shared.places[b.id] {
            guard let i = chapters.firstIndex(where: { $0.id == p.chapterId }) ?? p.chapterIndex.flatMap({ chapters.indices.contains($0) ? $0 : nil }) else { return }
            chapter = i
            fraction = (p.chapterProgress ?? 0) / 100
        } else if case .file(let f, _) = target, let d = UserDefaults.standard.data(forKey: "book.\(f.lastPathComponent)"),
                  let p = try? JSONDecoder().decode(Old.self, from: d), chapters.indices.contains(p.chapter) {
            // Places saved by the first version of the app.
            chapter = p.chapter
            fraction = p.fraction
        }
    }
    private func show() async {
        guard let book, chapters.indices.contains(chapter) else { return }
        let i = chapter
        content = nil
        error = nil
        do {
            let c = try await book.content(chapters[i])
            if i == chapter { content = c }
        } catch { if i == chapter, !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func startListening() {
        guard let book else { return }
        narrator.start(book, chapters, chapter: chapter, fraction: fraction)
    }
    private func go(_ i: Int) {
        guard chapters.indices.contains(i) else { return }
        if isListening { narrator.jump(chapter: i); return }
        fraction = 0
        chapter = i
        save(0)
        Task { await show() }
    }
    private func save(_ f: Double) {
        fraction = f
        // While it is read aloud, the voice keeps the place.
        guard let book, !isListening, chapters.indices.contains(chapter) else { return }
        var line: Int?
        if case .text(let p, _) = content { line = Int((f * Double(max(0, p.count - 1))).rounded()) }
        BookShelf.shared.record(book.id, chapters[chapter], index: chapter, of: chapters.count, fraction: f, line: line)
    }
}

private struct NarratorControls: View {
    var narrator: Narrator
    var settings: () -> Void
    var body: some View {
        VStack(spacing: 2) {
            if let e = narrator.error { Text(e).font(.caption).foregroundStyle(Theme.accent).lineLimit(2) }
            HStack {
                icon("slider.horizontal.3", "Voice and speed", settings)
                Spacer()
                icon("backward.end", "Previous paragraph") { narrator.skip(-1) }
                Group {
                    if narrator.phase == .loading { ProgressView().frame(width: 52, height: 48) }
                    else { icon(narrator.phase == .speaking ? "pause.fill" : "play.fill", narrator.phase == .speaking ? "Pause" : "Play") { narrator.toggle() } }
                }
                .font(.title2)
                icon("forward.end", "Next paragraph") { narrator.skip(1) }
                Spacer()
                icon("xmark", "Stop listening") { narrator.stop() }
            }
        }
        .padding(.horizontal).padding(.vertical, 4)
        .background(Theme.surface)
    }
    private func icon(_ name: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: name).frame(width: 52, height: 48).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

private struct VoiceSettings: View {
    @State private var narrator = Narrator.shared
    @State private var voice = Narrator.shared.voiceId
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Speed") {
                    Slider(value: $narrator.speed, in: 0...1, step: 0.1) { Text("Speed") } minimumValueLabel: { Image(systemName: "tortoise") } maximumValueLabel: { Image(systemName: "hare") }
                        onEditingChanged: { if !$0 { narrator.restartLine() } }
                }
                Section {
                    ForEach(narrator.bookVoices, id: \.identifier) { v in
                        Button { voice = v.identifier; narrator.voiceId = v.identifier } label: {
                            HStack {
                                Text(v.name).foregroundStyle(Theme.ink)
                                if v.quality != .default { Text(v.quality == .premium ? "Premium" : "Enhanced").font(.caption).foregroundStyle(Theme.muted) }
                                Spacer()
                                Text(Locale.current.localizedString(forIdentifier: v.language) ?? v.language).font(.caption).foregroundStyle(Theme.muted)
                                if v.identifier == voice { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                } header: { Text("Voice") } footer: {
                    Text("More natural voices are free downloads: iOS Settings, Accessibility, Read & Speak (or Spoken Content), Voices.")
                }
            }
            .navigationTitle("Voice and speed").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Keeps the narration in reach while the user is elsewhere in the app.
struct NarratorBar: View {
    @State private var narrator = Narrator.shared
    var body: some View {
        if narrator.isActive, let book = narrator.book {
            HStack(spacing: 12) {
                Image(systemName: "headphones").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(book.title).font(.subheadline.weight(.semibold))
                    if narrator.chapters.indices.contains(narrator.chapter) { Text(narrator.chapters[narrator.chapter].title).font(.caption).foregroundStyle(Theme.muted) }
                }
                .lineLimit(1)
                Spacer()
                Button(narrator.phase == .speaking ? "Pause" : "Play", systemImage: narrator.phase == .speaking ? "pause.fill" : "play.fill") { narrator.toggle() }
                Button("Stop", systemImage: "xmark") { narrator.stop() }
            }
            .labelStyle(BarLabels()).padding(.horizontal).frame(minHeight: 56).background(Theme.elevated)
        }
    }
    private struct BarLabels: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.icon.frame(width: 44, height: 44).contentShape(.rect) }
    }
}

/// One chapter. The book's own scripts never run, and it cannot open web pages inside the reader.
private struct BookPage: UIViewRepresentable {
    var content: BookContent
    var root: URL?
    var start: Double
    var size: Int
    var paper: BookReader.Paper
    /// The paragraph that is being read aloud.
    var spoken: String?
    var moved: (Double) -> Void
    var jump: (String) -> Void

    final class Coordinator: NSObject, WKNavigationDelegate, UIScrollViewDelegate {
        var page: BookPage
        var ready = false
        init(_ p: BookPage) { page = p }
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
            style(w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak w] in
                guard let self, let w else { return }
                let s = w.scrollView
                if self.page.start > 0 { s.contentOffset.y = max(0, (s.contentSize.height - s.bounds.height) * self.page.start) }
                self.ready = true
                w.alpha = 1
                self.mark(w)
            }
        }
        func style(_ w: WKWebView) {
            let c = page.paper.css
            let css = """
            html{-webkit-text-size-adjust:\(page.size)%!important;background:\(c.back)!important}
            body{background:\(c.back)!important;color:\(c.text)!important;margin:0 auto!important;padding:16px 22px 60px!important;max-width:42em;line-height:1.55!important;font-family:ui-serif,Georgia,serif;overflow-wrap:break-word}
            body *{color:inherit!important;background-color:transparent!important}img,svg{max-width:100%!important;height:auto!important}pre{white-space:pre-wrap}
            body .harbor-now{background-color:\(c.now)!important;border-radius:4px}
            """
            guard let d = try? JSONEncoder().encode(css), let text = String(data: d, encoding: .utf8) else { return }
            w.evaluateJavaScript("""
            (function(){var s=document.getElementById('harbor-style');if(!s){s=document.createElementNS('http://www.w3.org/1999/xhtml','style');s.id='harbor-style';document.documentElement.appendChild(s)}s.textContent=\(text);
            if(!document.querySelector('meta[name=viewport]')){var m=document.createElementNS('http://www.w3.org/1999/xhtml','meta');m.setAttribute('name','viewport');m.setAttribute('content','width=device-width,initial-scale=1');(document.head||document.documentElement).appendChild(m)}})()
            """)
        }
        /// Marks the paragraph that is spoken and keeps it in view.
        func mark(_ w: WKWebView) {
            guard ready else { return }
            w.evaluateJavaScript("""
            (function(t){var o=document.querySelector('.harbor-now');if(o)o.classList.remove('harbor-now');if(!t)return;
            var n=function(s){return s.replace(/\\u00ad/g,'').replace(/\\s+/g,' ').trim()};
            var all=document.querySelectorAll('p,h1,h2,h3,h4,h5,h6,li,blockquote,dt,dd,td,figcaption,pre,div,section,article');
            var find=function(same){var hit=null;for(var i=0;i<all.length;i++){var x=n(all[i].textContent);
            if(same?x===t:x.indexOf(t)>=0){if(!hit||hit.contains(all[i]))hit=all[i]}}return hit};
            var hit=find(true)||find(false);if(!hit)return;hit.classList.add('harbor-now');
            var r=hit.getBoundingClientRect();if(r.top<80||r.bottom>window.innerHeight*0.7)hit.scrollIntoView({block:r.height>window.innerHeight*0.6?'start':'center',behavior:'smooth'})})(\(SourceEngine.json(page.spoken)))
            """)
        }
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let u = a.request.url else { return decisionHandler(.cancel) }
            if a.navigationType == .linkActivated {
                if !u.isFileURL { UIApplication.shared.open(u); return decisionHandler(.cancel) }
                if case .page(let file) = page.content, u.lastPathComponent != file.lastPathComponent { page.jump(u.lastPathComponent); return decisionHandler(.cancel) }
            }
            decisionHandler(u.isFileURL || u.scheme == "about" ? .allow : .cancel)
        }
        func scrollViewDidEndDecelerating(_ s: UIScrollView) { report(s) }
        func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate d: Bool) { if !d { report(s) } }
        private func report(_ s: UIScrollView) {
            let room = s.contentSize.height - s.bounds.height
            if ready, room > 0 { page.moved(min(1, max(0, s.contentOffset.y / room))) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.websiteDataStore = .nonPersistent()
        let w = WKWebView(frame: .zero, configuration: c)
        w.isOpaque = false
        w.backgroundColor = .black
        w.alpha = 0
        w.navigationDelegate = context.coordinator
        w.scrollView.delegate = context.coordinator
        switch content {
        case .page(let file): w.loadFileURL(file, allowingReadAccessTo: root ?? file.deletingLastPathComponent())
        case .text(let paragraphs, let images):
            func safe(_ s: String) -> String {
                s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
            }
            let body = paragraphs.map { "<p>\(safe($0))</p>" }.joined() + images.map { "<img src=\"\(safe($0.absoluteString))\">" }.joined()
            w.loadHTMLString("<!doctype html><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><body>\(body)", baseURL: nil)
        }
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {
        let old = context.coordinator.page
        context.coordinator.page = self
        if old.size != size || old.paper != paper { context.coordinator.style(w) }
        if old.spoken != spoken { context.coordinator.mark(w) }
    }
}
