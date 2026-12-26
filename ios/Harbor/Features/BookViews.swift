import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct BooksView: View {
    @State private var mine: [URL] = []
    @State private var books: [Book] = []
    @State private var query = ""
    @State private var page = 0
    @State private var more = true
    @State private var isLoading = false
    @State private var error: String?
    @State private var importing = false
    @State private var open: URL?

    var body: some View {
        List {
            Section("My books") {
                ForEach(mine, id: \.self) { f in
                    Button { open = f } label: { Label(f.deletingPathExtension().lastPathComponent, systemImage: "book") }
                        .swipeActions { Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: f); refresh() } }
                }
                Button("Import EPUB files", systemImage: "square.and.arrow.down") { importing = true }
            }
            .listRowBackground(Theme.surface)
            Section("Free classics from Project Gutenberg") {
                ForEach(books) { b in
                    NavigationLink { BookView(book: b, open: $open, changed: refresh) } label: { BookRow(book: b) }
                        .onAppear { if b.id == books.last?.id { Task { await load() } } }
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.accent) }
                else if isLoading { ProgressView() }
            }
            .listRowBackground(Theme.surface)
        }
        .harborList()
        .navigationTitle("Books").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Title or author")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.epub], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { _ = Files.importPicked(urls, into: "Books"); refresh() }
        }
        .fullScreenCover(item: $open) { BookReader(file: $0) }
        .task(id: query) {
            refresh()
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            books = []; page = 0; more = true; isLoading = false
            await load()
        }
    }
    private func refresh() { mine = Files.list("Books", extensions: ["epub"]) }
    private func load() async {
        guard !isLoading, more else { return }
        isLoading = true
        error = nil
        let q = query
        do {
            let r = try await Gutendex.books(search: q, page: page + 1)
            guard q == query else { return }
            page += 1
            let known = Set(books.map(\.id))
            books += r.books.filter { !known.contains($0.id) }
            more = r.more
        } catch { if q == query { self.error = error.localizedDescription } }
        isLoading = false
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

private struct BookRow: View {
    var book: Book
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: book.cover, side: 72, placeholder: "book").frame(width: 48, height: 72).clipShape(.rect(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(book.author).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
        }
    }
}

private struct BookView: View {
    var book: Book
    @Binding var open: URL?
    var changed: () -> Void
    @State private var busy = false
    @State private var error: String?
    private var file: URL {
        let safe = book.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: " ").prefix(80)
        return Files.documents("Books").appending(path: "\(safe).epub")
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                RemoteImage(url: book.cover, side: 260, mode: .fit, placeholder: "book").frame(height: 260)
                Text(book.title).font(.title3.bold()).multilineTextAlignment(.center)
                Text(book.author).foregroundStyle(Theme.muted)
                Button(busy ? "Downloading" : "Read") { Task { await read() } }.buttonStyle(PrimaryButton()).disabled(busy)
                if let error { Text(error).foregroundStyle(Theme.accent) }
                if let s = book.summary { Text(s).foregroundStyle(Theme.ink.opacity(0.85)).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .padding().frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .navigationBarTitleDisplayMode(.inline)
    }
    private func read() async {
        if FileManager.default.fileExists(atPath: file.path) { open = file; return }
        guard let u = book.epub else { return }
        busy = true
        error = nil
        do {
            let d = try await HTTP.get(u, timeout: 90)
            _ = try ZipArchive(data: d)
            try d.write(to: file, options: .atomic)
            changed()
            open = file
        } catch { self.error = error.localizedDescription }
        busy = false
    }
}

struct BookReader: View {
    var file: URL
    @State private var book: Epub?
    @State private var error: String?
    @State private var chapter = 0
    @State private var fraction = 0.0
    @State private var contents = false
    @AppStorage("book.size") private var size = 110
    @AppStorage("book.paper") private var paper = Paper.black
    @Environment(\.dismiss) private var dismiss
    enum Paper: String, CaseIterable {
        case black = "Black", sepia = "Sepia", white = "White"
        var css: (back: String, text: String) {
            switch self { case .black: ("#000", "#d8d8d8"); case .sepia: ("#f4ecd8", "#3b2f1e"); case .white: ("#fff", "#111") }
        }
    }
    private struct Place: Codable { var chapter: Int; var fraction: Double }
    private var key: String { "book.\(file.lastPathComponent)" }

    var body: some View {
        NavigationStack {
            Group {
                if let book {
                    BookPage(file: book.chapters[chapter].file, root: book.root, start: fraction, size: size, paper: paper) { save($0) }
                        jump: { path in if let i = book.chapters.firstIndex(where: { $0.file.lastPathComponent == path }) { go(i) } }
                        .id(chapter)
                        .ignoresSafeArea(edges: .horizontal)
                } else if let error { Message(title: "Cannot open", icon: "exclamationmark.triangle", text: error) }
                else { ProgressView() }
            }
            .navigationTitle(book?.chapters[chapter].title ?? "").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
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
                    Button("Contents") { contents = true }
                    Spacer()
                    Button("Next", systemImage: "chevron.right") { go(chapter + 1) }.disabled(chapter + 1 >= (book?.chapters.count ?? 0))
                }
            }
            .sheet(isPresented: $contents) {
                NavigationStack {
                    List(book?.chapters ?? []) { c in Button { go(c.id); contents = false } label: { Text(c.title).fontWeight(c.id == chapter ? .bold : .regular) } }
                        .navigationTitle("Contents").navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .task {
            do {
                let file = file
                let b = try await Task.detached { try Epub.open(file) }.value
                if let d = UserDefaults.standard.data(forKey: key), let p = try? JSONDecoder().decode(Place.self, from: d) {
                    chapter = min(max(0, p.chapter), b.chapters.count - 1)
                    fraction = p.fraction
                }
                book = b
            } catch { self.error = error.localizedDescription }
        }
    }
    private func go(_ i: Int) {
        guard let book, book.chapters.indices.contains(i) else { return }
        fraction = 0
        chapter = i
        save(0)
    }
    private func save(_ f: Double) {
        UserDefaults.standard.set(try? JSONEncoder().encode(Place(chapter: chapter, fraction: f)), forKey: key)
    }
}

/// One chapter. The book's own scripts never run, and it cannot open web pages inside the reader.
private struct BookPage: UIViewRepresentable {
    var file: URL
    var root: URL
    var start: Double
    var size: Int
    var paper: BookReader.Paper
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
            }
        }
        func style(_ w: WKWebView) {
            let c = page.paper.css
            let css = """
            html{-webkit-text-size-adjust:\(page.size)%!important;background:\(c.back)!important}
            body{background:\(c.back)!important;color:\(c.text)!important;margin:0 auto!important;padding:16px 22px 60px!important;max-width:42em;line-height:1.55!important;font-family:ui-serif,Georgia,serif;overflow-wrap:break-word}
            body *{color:inherit!important;background-color:transparent!important}img,svg{max-width:100%!important;height:auto!important}pre{white-space:pre-wrap}
            """
            guard let d = try? JSONEncoder().encode(css), let text = String(data: d, encoding: .utf8) else { return }
            w.evaluateJavaScript("""
            (function(){var s=document.getElementById('harbor-style');if(!s){s=document.createElementNS('http://www.w3.org/1999/xhtml','style');s.id='harbor-style';document.documentElement.appendChild(s)}s.textContent=\(text);
            if(!document.querySelector('meta[name=viewport]')){var m=document.createElementNS('http://www.w3.org/1999/xhtml','meta');m.setAttribute('name','viewport');m.setAttribute('content','width=device-width,initial-scale=1');(document.head||document.documentElement).appendChild(m)}})()
            """)
        }
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let u = a.request.url else { return decisionHandler(.cancel) }
            if a.navigationType == .linkActivated {
                if !u.isFileURL { UIApplication.shared.open(u); return decisionHandler(.cancel) }
                if u.lastPathComponent != page.file.lastPathComponent { page.jump(u.lastPathComponent); return decisionHandler(.cancel) }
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
        w.loadFileURL(file, allowingReadAccessTo: root)
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {
        let old = context.coordinator.page
        context.coordinator.page = self
        if old.size != size || old.paper != paper { context.coordinator.style(w) }
    }
}
