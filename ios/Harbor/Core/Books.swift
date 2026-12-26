import Foundation
import Observation

struct Book: Codable, Hashable, Identifiable, Sendable {
    /// The desktop's id: "source:<provider>:<item>", both parts percent-encoded.
    var id: String
    var title: String
    var author: String
    var summary: String?
    var cover: URL?
    var epub: URL?
    var altTitle: String?
    var year: Int?
    var status: String?
    var genres: [String]?
    var originalLanguage: String?
    var chapters: Int?
    var volumes: Int?
    var score: Double?
    /// Search order of the source stays; these only sort and filter what is loaded.
    var trending: Double?

    static func route(_ provider: String, _ item: String) -> String { "source:\(HTTP.encode(provider)):\(HTTP.encode(item))" }
    /// Provider and item behind the id.
    var parts: (provider: String, item: String)? { Self.parts(id) }
    static func parts(_ id: String) -> (provider: String, item: String)? {
        let p = id.split(separator: ":", maxSplits: 2).map(String.init)
        guard p.count == 3, p[0] == "source", let a = p[1].removingPercentEncoding, let b = p[2].removingPercentEncoding else { return nil }
        return (a, b)
    }
}

struct BookChapter: Hashable, Identifiable, Sendable { var id: String; var title: String; var volume: String? }

/// What one chapter shows: its own page from an EPUB, or text from a source.
enum BookContent: Sendable {
    case page(URL)
    case text([String], images: [URL])
}

/// Books from sources the user has added.
struct BookSource: Hashable, Sendable {
    var record: SourceRecord
    var name: String { record.name }

    private struct Row: Decodable {
        var sourceItemId: String; var title: String; var authors: [String]?; var description: String?; var cover: String?
        var altTitle: String?; var year: Int?; var status: String?; var genres: [String]?; var originalLanguage: String?
        var chapters: Int?; var volumes: Int?; var score: Double?; var trendingScore: Double?
    }
    private func book(_ r: Row) -> Book {
        Book(id: Book.route(record.bookProvider, r.sourceItemId), title: r.title, author: (r.authors ?? []).joined(separator: ", "),
             summary: r.description.flatMap { $0.isEmpty ? nil : $0 }, cover: r.cover.flatMap(URL.init(string:)),
             altTitle: r.altTitle, year: r.year, status: r.status, genres: r.genres, originalLanguage: r.originalLanguage,
             chapters: r.chapters, volumes: r.volumes, score: r.score, trending: r.trendingScore)
    }
    func browse(search: String, page: Int) async throws -> (books: [Book], more: Bool) {
        let offset = (page - 1) * MangaSource.pageSize
        let rows = search.isEmpty
            ? try await SourceEngine.shared.call(LossyArray<Row>.self, "run", record, "popular", [offset])
            : try await SourceEngine.shared.call(LossyArray<Row>.self, "run", record, "search", Arguments(search, offset))
        return (rows.values.map(book), !rows.values.isEmpty)
    }
    func detail(_ b: Book) async throws -> Book {
        guard let item = b.parts?.item, let r = try await SourceEngine.shared.call(Row?.self, "run", record, "detail", [item]) else { return b }
        var full = book(r)
        full.id = b.id
        full.cover = full.cover ?? b.cover
        if full.author.isEmpty { full.author = b.author }
        return full
    }
    func chapters(_ b: Book) async throws -> [BookChapter] {
        struct Line: Decodable { var id: String; var title: String?; var volumeTitle: String?; var volume: String? }
        guard let item = b.parts?.item else { return [] }
        return try await SourceEngine.shared.call(LossyArray<Line>.self, "run", record, "chapters", [item]).values.enumerated().map { i, c in
            BookChapter(id: c.id, title: c.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(i + 1)", volume: c.volumeTitle ?? c.volume)
        }
    }
    func content(_ chapter: String) async throws -> BookContent {
        struct Text: Decodable { var text: String?; var images: [String]? }
        let c = try await SourceEngine.shared.call(Text.self, "run", record, "content", [chapter])
        let images = (c.images ?? []).compactMap(URL.init(string:)).filter(SourceHTTP.isPublic)
        let paragraphs = Self.paragraphs(c.text ?? "")
        if paragraphs.isEmpty, images.isEmpty { throw SourceEngine.Failure(message: "This chapter is empty.") }
        return .text(paragraphs, images: images)
    }
    /// ebookParagraphs in src/lib/ebook/chapter-locations.ts, so a place in the text is the same line on every device.
    static func paragraphs(_ s: String) -> [String] {
        s.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n{2,}", with: "\u{1}", options: .regularExpression)
            .split(separator: "\u{1}").map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    @MainActor static var all: [BookSource] { SourceStore.shared.on(.ebook).map(BookSource.init) }
    @MainActor static func find(_ provider: String) -> BookSource? {
        SourceStore.shared.records.first { $0.media == .ebook && $0.bookProvider == provider }.map(BookSource.init)
    }
}

/// Something the reader can open: chapters in order and a way to get each one.
struct ReadableBook: Identifiable, Sendable {
    /// Where the reading place is kept; the desktop's book id when it has one.
    var id: String
    var title: String
    var author = ""
    var cover: URL?
    var load: @Sendable () async throws -> [BookChapter]
    var content: @Sendable (BookChapter) async throws -> BookContent
    /// Folder of an unpacked EPUB; its pages may read files there.
    var root: URL?

    static func epub(_ file: URL, _ e: Epub, id: String?, item: String?) -> ReadableBook {
        let chapters = e.chapters.map { c in
            BookChapter(id: item.flatMap { SourceEngine.json([$0, c.path]) } ?? c.path, title: c.title)
        }
        let files = Dictionary(zip(chapters.map(\.id), e.chapters.map(\.file))) { a, _ in a }
        return ReadableBook(id: id ?? "file:" + file.lastPathComponent, title: e.title, load: { chapters }, content: { c in
            guard let f = files[c.id] else { throw Epub.Failure.invalid }
            return .page(f)
        }, root: e.root)
    }
    static func source(_ s: BookSource, _ b: Book) -> ReadableBook {
        ReadableBook(id: b.id, title: b.title, author: b.author, cover: b.cover, load: { try await s.chapters(b) }, content: { try await s.content($0.id) })
    }
}

/// Reading places and the user's list of books, in the desktop's record format (src/lib/ebook/reader-state.ts).
struct BookPlace: Codable, Hashable, Sendable {
    var chapterId: String
    var chapterTitle: String
    /// Milliseconds.
    var updatedAt: Double
    /// Percent.
    var chapterProgress: Double?
    var bookProgress: Double?
    var chapterIndex: Int?
    var totalChapters: Int?
    /// Paragraph, for texts that have the same paragraphs on every device.
    var line: Int?
}

/// EBookBookmark in src/lib/ebook/reader-state.ts.
struct BookMark: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var bookId: String
    var chapterId: String
    var chapterTitle: String
    var chapterLabel: String?
    var volumeLabel: String?
    var line: Int
    var preview: String
    var createdAt: Double
}

@MainActor @Observable
final class BookShelf {
    static let shared = BookShelf()
    private(set) var saved: [String: Book] = [:]
    private(set) var places: [String: BookPlace] = [:]
    /// Which book a downloaded file is, by file name.
    private(set) var downloads: [String: Book] = [:]
    /// The heart; `saved` is the shelf.
    private(set) var favorites: [String: Book] = [:]
    private(set) var marks: [String: [BookMark]] = [:]
    /// Bookmarks removed here whose removal the account has not seen yet.
    private(set) var unmarked: [String: Set<String>] = [:]
    /// Books that were opened here, so a reading place has a title and a cover without being on the shelf.
    private(set) var opened: [String: Book] = [:]
    /// Taken off the Continue row; a later reading brings the book back.
    private(set) var hidden: [String: Double] = [:]
    private struct Saved: Codable {
        var saved: [String: Book]; var places: [String: BookPlace]; var downloads: [String: Book]?
        var favorites: [String: Book]?; var marks: [String: [BookMark]]?; var unmarked: [String: Set<String>]?
        var opened: [String: Book]?; var hidden: [String: Double]?
    }
    @ObservationIgnored private let file: String

    init(file: String = "books.json") {
        self.file = file
        if let s = Files.load(Saved.self, file) { saved = s.saved; places = s.places; downloads = s.downloads ?? [:]; take(s) }
    }
    private func take(_ s: Saved?) { favorites = s?.favorites ?? [:]; marks = s?.marks ?? [:]; unmarked = s?.unmarked ?? [:]; opened = s?.opened ?? [:]; hidden = s?.hidden ?? [:] }
    private func all(downloads d: [String: Book]?) -> Saved {
        Saved(saved: saved, places: places, downloads: d, favorites: favorites, marks: marks, unmarked: unmarked, opened: opened, hidden: hidden)
    }
    private func save() { Files.save(all(downloads: downloads), file) }
    /// Downloaded files stay, they belong to the phone.
    func swap(from old: String, to new: String) {
        Files.save(all(downloads: nil), old + "-" + file)
        let s = Files.load(Saved.self, new + "-" + file)
        saved = s?.saved ?? [:]
        places = s?.places ?? [:]
        take(s)
        save()
    }
    var books: [Book] { saved.values.sorted { (places[$0.id]?.updatedAt ?? 0, $1.title) > (places[$1.id]?.updatedAt ?? 0, $0.title) } }

    /// Books with a reading place, the latest first.
    var current: [(book: Book, place: BookPlace)] {
        places.compactMap { id, p in
            guard p.updatedAt > hidden[id] ?? 0, let b = saved[id] ?? favorites[id] ?? opened[id] ?? downloads.values.first(where: { $0.id == id }) else { return nil }
            return (b, p)
        }.sorted { $0.place.updatedAt > $1.place.updatedAt }
    }
    func opening(_ b: Book) { opened[b.id] = b; save() }
    func hide(_ id: String) { hidden[id] = places[id]?.updatedAt; save() }
    func toggle(_ b: Book) {
        saved[b.id] = saved[b.id] == nil ? b : nil
        save()
        HarborSync.shared.edited(.ebooks, "0:" + b.id)
    }
    var loved: [Book] { favorites.values.sorted { $0.title < $1.title } }
    func toggleFavorite(_ b: Book) {
        favorites[b.id] = favorites[b.id] == nil ? b : nil
        save()
        HarborSync.shared.edited(.ebooks, "1:" + b.id)
    }
    /// One bookmark for each place, the newest first (addEBookBookmark in src/lib/ebook/reader-state.ts).
    func mark(_ book: String, _ c: BookChapter, line: Int, preview: String) {
        let now = (Date().timeIntervalSince1970 * 1000).rounded()
        let gone = (marks[book] ?? []).filter { $0.chapterId == c.id && $0.line == line }.map(\.id)
        let new = BookMark(id: "bm" + String(Int(now), radix: 36), bookId: book, chapterId: c.id, chapterTitle: c.title, volumeLabel: c.volume, line: line,
                           preview: String(preview.prefix(180)), createdAt: now)
        marks[book] = Array(([new] + (marks[book] ?? []).filter { !gone.contains($0.id) }).prefix(300))
        unmarked[book, default: []].formUnion(gone)
        save()
        HarborSync.shared.edited(.ebookreader, book)
    }
    func unmark(_ m: BookMark) {
        marks[m.bookId]?.removeAll { $0.id == m.id }
        unmarked[m.bookId, default: []].insert(m.id)
        save()
        HarborSync.shared.edited(.ebookreader, m.bookId)
    }
    func adopt(marks m: [String: [BookMark]]) {
        for (id, list) in m { marks[id] = list; unmarked[id] = nil }
        save()
    }
    func adopt(favorites f: [Book], removed: Set<String>) {
        for x in f { var x = x; x.cover = x.cover ?? favorites[x.id]?.cover; favorites[x.id] = x }
        removed.forEach { favorites[$0] = nil }
        save()
    }
    func downloaded(_ b: Book, as name: String) { downloads[name] = b; save() }
    func record(_ book: String, _ c: BookChapter, index: Int, of total: Int, fraction: Double, line: Int? = nil) {
        let percent = (min(1, max(0, fraction)) * 100).rounded()
        places[book] = BookPlace(chapterId: c.id, chapterTitle: c.title, updatedAt: (Date().timeIntervalSince1970 * 1000).rounded(), chapterProgress: percent,
                                 bookProgress: total > 0 ? ((Double(index) + percent / 100) / Double(total) * 100).rounded() : nil,
                                 chapterIndex: index, totalChapters: total, line: line)
        save()
        HarborSync.shared.edited(.ebookreader, book)
    }
    func adopt(places p: [String: BookPlace]) {
        for (id, x) in p where x.updatedAt > (places[id]?.updatedAt ?? 0) { places[id] = x }
        save()
    }
    func adopt(books b: [Book], removed: Set<String>) {
        for x in b { var x = x; x.cover = x.cover ?? saved[x.id]?.cover; x.epub = saved[x.id]?.epub; saved[x.id] = x }
        removed.forEach { saved[$0] = nil }
        save()
    }
}

/// Project Gutenberg through Gutendex, Harbor's built-in book source (src/lib/ebook/gutendex.ts).
enum Gutendex {
    /// sourceId("gutendex", …) on the desktop.
    static let provider = "gutendex:1pmzzdd"
    private struct Page: Decodable { var next: String?; var results: LossyArray<Row> }
    private struct Row: Decodable {
        struct Author: Decodable { var name: String }
        var id: Int; var title: String; var authors: [Author]?; var formats: [String: String]?; var summaries: [String]?; var subjects: [String]?; var languages: [String]?
    }
    static func books(search: String = "", page: Int = 1) async throws -> (books: [Book], more: Bool) {
        let q = search.trimmingCharacters(in: .whitespaces)
        let link = "https://gutendex.com/books/?page=\(page)" + (q.isEmpty ? "&languages=en" : "&search=\(HTTP.encode(q))")
        guard let u = URL(string: link) else { throw URLError(.badURL) }
        let p = try await HTTP.json(Page.self, u, maxAge: 86_400, timeout: 45)
        let books = p.results.values.compactMap { r -> Book? in
            guard let epub = r.formats?.first(where: { $0.key.hasPrefix("application/epub+zip") })?.value else { return nil }
            let cover = r.formats?.first { $0.key.hasPrefix("image/jpeg") }?.value
            return Book(id: Book.route(provider, String(r.id)), title: r.title, author: (r.authors ?? []).map { flip($0.name) }.joined(separator: ", "),
                        summary: r.summaries?.first, cover: cover.flatMap(URL.init(string:)), epub: URL(string: epub),
                        genres: genres(r.subjects ?? []), originalLanguage: r.languages?.first)
        }
        return (books, p.next != nil)
    }
    /// "Horror tales -- Fiction" and the like, without repeats.
    static func genres(_ subjects: [String]) -> [String] {
        var out: [String] = []
        for s in subjects { if let g = s.components(separatedBy: " -- ").first, g.count < 28, !out.contains(g) { out.append(g) } }
        return Array(out.prefix(6))
    }
    static func epub(_ item: String) async throws -> URL {
        guard Int(item) != nil, let u = URL(string: "https://gutendex.com/books/\(item)") else { throw URLError(.badURL) }
        let r = try await HTTP.json(Row.self, u, maxAge: 7 * 86_400, timeout: 45)
        guard let link = r.formats?.first(where: { $0.key.hasPrefix("application/epub+zip") })?.value, let e = URL(string: link) else { throw Epub.Failure.invalid }
        return e
    }
    static func flip(_ name: String) -> String {
        let p = name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return p.count == 2 ? "\(p[1]) \(p[0])" : name
    }
}

/// An EPUB unpacked to a folder: the chapters in reading order and their titles.
struct Epub: Sendable {
    struct Chapter: Hashable, Identifiable, Sendable { var id: Int; var title: String; var file: URL; var path: String }
    var title: String
    var root: URL
    var chapters: [Chapter]

    enum Failure: LocalizedError {
        case invalid, protected
        var errorDescription: String? {
            self == .protected ? "This book is copy-protected and cannot be opened here." : "This EPUB could not be read."
        }
    }

    static func open(_ file: URL) throws -> Epub {
        let zip = try ZipArchive(url: file)
        if zip["META-INF/rights.xml"] != nil { throw Failure.protected }
        guard let ce = zip["META-INF/container.xml"],
              let opfPath = XMLNodes.parse(try zip.read(ce)).first(where: { $0.name == "rootfile" })?.attributes["full-path"],
              let oe = zip[opfPath] else { throw Failure.invalid }
        let opf = XMLNodes.parse(try zip.read(oe))
        let folder = (opfPath as NSString).deletingLastPathComponent

        let root = URL.cachesDirectory.appending(path: "epub/\(file.deletingPathExtension().lastPathComponent)")
        let done = root.appending(path: ".complete")
        if !FileManager.default.fileExists(atPath: done.path) {
            try? FileManager.default.removeItem(at: root)
            for e in zip.entries {
                let target = root.appending(path: e.path).standardizedFileURL
                // A path with ../ must not leave the book's own folder.
                guard target.path.hasPrefix(root.standardizedFileURL.path + "/") else { continue }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try zip.read(e).write(to: target)
            }
            try Data().write(to: done)
        }

        var manifest: [String: String] = [:]
        for n in opf where n.name == "item" { if let i = n.attributes["id"], let h = n.attributes["href"] { manifest[i] = h } }
        func resolve(_ href: String, _ base: String) -> String {
            let clean = href.split(separator: "#").first.map(String.init) ?? href
            return ((base as NSString).appendingPathComponent(clean.removingPercentEncoding ?? clean) as NSString).standardizingPath
        }
        var titles: [String: String] = [:]
        if let ncx = manifest.values.first(where: { $0.lowercased().hasSuffix(".ncx") }).map({ resolve($0, folder) }), let e = zip[ncx] {
            var label = ""
            for n in XMLNodes.parse(try zip.read(e)) {
                if n.name == "text" { label = n.text }
                if n.name == "content", let src = n.attributes["src"] {
                    let path = resolve(src, (ncx as NSString).deletingLastPathComponent)
                    if titles[path] == nil { titles[path] = label }
                }
            }
        }
        var chapters: [Chapter] = []
        for n in opf where n.name == "itemref" {
            guard let href = n.attributes["idref"].flatMap({ manifest[$0] }) else { continue }
            let path = resolve(href, folder)
            guard zip[path] != nil else { continue }
            chapters.append(Chapter(id: chapters.count, title: titles[path] ?? "Section \(chapters.count + 1)", file: root.appending(path: path), path: path))
        }
        guard !chapters.isEmpty else { throw Failure.invalid }
        let title = opf.first { $0.name == "title" }?.text ?? file.deletingPathExtension().lastPathComponent
        return Epub(title: title, root: root, chapters: chapters)
    }
}

/// Flat list of XML elements in document order; enough for OPF, NCX and container files.
final class XMLNodes: NSObject, XMLParserDelegate {
    struct Node { var name: String; var attributes: [String: String]; var text = "" }
    private var nodes: [Node] = []
    private var stack: [Int] = []
    static func parse(_ d: Data) -> [Node] {
        let x = XMLNodes(), p = XMLParser(data: d)
        p.delegate = x
        p.parse()
        return x.nodes.map { var n = $0; n.text = n.text.trimmingCharacters(in: .whitespacesAndNewlines); return n }
    }
    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        stack.append(nodes.count)
        nodes.append(Node(name: e.split(separator: ":").last.map(String.init) ?? e, attributes: a))
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { if let i = stack.last { nodes[i].text += s } }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
}
