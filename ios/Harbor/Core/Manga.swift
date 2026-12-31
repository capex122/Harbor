import Foundation
import Observation

/// Ids are the desktop's, so progress and favorites mean the same title on every device.
struct Manga: Codable, Hashable, Identifiable, Sendable {
    var id: String
    /// Id of the source or server it comes from.
    var source: String
    var title: String
    var cover: String?
    var author: String?
    var summary: String?
    var altTitle: String?
    var year: Int?
    var status: String?
    var genres: [String]?
    var key: String { source + "|" + id }
}
struct MangaChapter: Hashable, Identifiable, Sendable {
    var id: String
    var number: String?
    var title: String
    var date: String?
    var group: String?
    var volume: String?
    /// What a server knows about it.
    var isRead = false
    var lastPage = 0
    var serverId: Int?
}
struct MangaPageRef: Hashable, Sendable { var url: URL; var headers: [String: String] }

/// Where manga comes from: a source that runs in this app, or one on the user's Suwayomi server.
enum MangaSource: Hashable, Identifiable, Sendable {
    case script(SourceRecord)
    case server(Suwayomi, id: String, name: String, lang: String)

    static let pageSize = 48
    var id: String {
        switch self { case .script(let r): r.id; case .server(let s, let id, _, _): s.sourceId + (id.isEmpty ? "" : "/" + id) }
    }
    /// The id that progress is stored under.
    var home: String { switch self { case .script(let r): r.id; case .server(let s, _, _, _): s.sourceId } }
    var name: String { switch self { case .script(let r): r.name; case .server(_, _, let n, _): n } }
    var lang: String { switch self { case .script(let r): r.lang ?? ""; case .server(_, _, _, let l): l } }
    var headers: [String: String] { switch self { case .script(let r): r.headers; case .server(let s, _, _, _): s.headers } }

    private struct Row: Decodable { var id: String; var title: String; var cover: String?; var author: String?; var description: String?
        var altTitle: String?; var year: Int?; var status: String?
    }
    private func manga(_ r: Row) -> Manga { Manga(id: r.id, source: home, title: r.title, cover: r.cover, author: r.author, summary: r.description, altTitle: r.altTitle, year: r.year, status: r.status) }

    func browse(search: String, page: Int) async throws -> (items: [Manga], more: Bool) {
        switch self {
        case .server(let s, let id, _, _): return try await s.browse(id, search: search, page: page)
        case .script(let r):
            let offset = (page - 1) * Self.pageSize
            let rows = search.isEmpty
                ? try await SourceEngine.shared.call(LossyArray<Row>.self, "run", r, "popular", [offset])
                : try await SourceEngine.shared.call(LossyArray<Row>.self, "run", r, "search", Arguments(search, offset))
            return (rows.values.map(manga), !rows.values.isEmpty)
        }
    }
    func detail(_ m: Manga) async throws -> Manga {
        switch self {
        case .server(let s, _, _, _): return try await s.details(m)
        case .script(let r):
            guard let d = try await SourceEngine.shared.call(Row?.self, "run", r, "detail", [m.id]) else { return m }
            var full = manga(d)
            full.id = m.id
            full.cover = full.cover ?? m.cover
            return full
        }
    }
    /// Newest first.
    func chapters(_ m: Manga) async throws -> [MangaChapter] {
        switch self {
        case .server(let s, _, _, _): return try await s.chapters(m)
        case .script(let r):
            struct Line: Decodable {
                var id: String; var chapter: String?; var title: String?; var group: String?; var publishAt: String?; var volume: String?
            }
            let rows = try await SourceEngine.shared.call(LossyArray<Line>.self, "run", r, "chapters", [m.id]).values.map { c in
                let number = c.chapter.flatMap { $0.isEmpty ? nil : $0 }
                let title = c.title.flatMap { $0.isEmpty ? nil : $0 }
                let label = [number.map { "Chapter \($0)" }, title].compactMap { $0 }
                return MangaChapter(id: c.id, number: number, title: label.count == 2 && label[1].contains(number ?? "") ? label[1] : label.isEmpty ? "Chapter" : label.joined(separator: ": "),
                                    date: c.publishAt, group: c.group, volume: c.volume.flatMap { $0.isEmpty ? nil : $0 })
            }
            return Self.newestFirst(rows)
        }
    }
    /// Sources list chapters in either order; the numbers tell which.
    static func newestFirst(_ rows: [MangaChapter]) -> [MangaChapter] {
        let n = rows.compactMap { $0.number.flatMap(Double.init) }
        guard let first = n.first, let last = n.last, first < last else { return rows }
        return rows.reversed()
    }
    func pages(_ c: MangaChapter) async throws -> [MangaPageRef] {
        switch self {
        case .server(let s, _, _, _): return try await s.images(c).map { MangaPageRef(url: $0, headers: s.headers) }
        case .script(let r):
            struct Line: Decodable { var url: String; var headers: [String: String]? }
            return try await SourceEngine.shared.call(LossyArray<Line>.self, "run", r, "pageUrls", [c.id]).values.compactMap { p in
                guard let u = URL(string: p.url), SourceHTTP.isPublic(u) else { return nil }
                return MangaPageRef(url: u, headers: r.headers.merging(p.headers ?? [:]) { $1 })
            }
        }
    }

    /// All sources that are switched on.
    @MainActor static var all: [MangaSource] { SourceStore.shared.on(.manga).map(MangaSource.script) }
    @MainActor static func find(_ home: String) -> MangaSource? {
        if let r = SourceStore.shared.record(.manga, home) { return .script(r) }
        if let s = Suwayomi.saved, s.sourceId == home { return .server(s, id: "", name: "Suwayomi", lang: "") }
        return nil
    }
}

/// A search has a text and a number in one argument list.
struct Arguments: Encodable, Sendable {
    var text: String
    var number: Int
    init(_ t: String, _ n: Int) { text = t; number = n }
    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(text)
        try c.encode(number)
    }
}

/// Reading progress and favorites, in the desktop's record format (src/lib/manga-progress.ts).
struct MangaProgress: Codable, Hashable, Sendable {
    var id: String
    var title: String
    var cover: String?
    var sourceId: String?
    var chapterId: String
    var chapterNumber: String?
    var chapterLabel: String
    /// Counted from 1.
    var page: Int
    var totalPages: Int
    /// Milliseconds.
    var updatedAt: Double
    var completed: Bool?
}
struct MangaFavorite: Codable, Hashable, Sendable {
    var id: String; var title: String; var altTitle: String?; var cover: String?; var sourceId: String?; var addedAt: Double?
}

/// MangaBookmark in src/lib/manga-bookmarks.ts.
struct MangaMark: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var mangaId: String
    var title: String
    var cover: String?
    var sourceId: String?
    var chapterId: String
    var chapterNumber: String?
    var chapterLabel: String
    /// Counted from 1.
    var page: Int
    var totalPages: Int
    var name: String
    var createdAt: Double
}

@MainActor @Observable
final class MangaShelf {
    static let shared = MangaShelf()
    private(set) var progress: [String: MangaProgress] = [:]
    private(set) var read: [String: Set<String>] = [:]
    private(set) var favorites: [String: MangaFavorite] = [:]
    /// Taken off the Continue row; a later reading brings the title back.
    private(set) var hidden: [String: Double] = [:]
    private(set) var marks: [String: MangaMark] = [:]
    private struct Saved: Codable {
        var progress: [String: MangaProgress]; var read: [String: Set<String>]; var favorites: [String: MangaFavorite]; var hidden: [String: Double]?
        var marks: [String: MangaMark]?
    }
    private var all: Saved { Saved(progress: progress, read: read, favorites: favorites, hidden: hidden, marks: marks) }
    @ObservationIgnored private let file: String

    init(file: String = "manga.json") {
        self.file = file
        if let s = Files.load(Saved.self, file) { progress = s.progress; read = s.read; favorites = s.favorites; hidden = s.hidden ?? [:]; marks = s.marks ?? [:] }
    }
    private func save() { Files.save(all, file) }

    func swap(from old: String, to new: String) {
        Files.save(all, old + "-" + file)
        let s = Files.load(Saved.self, new + "-" + file) ?? Saved(progress: [:], read: [:], favorites: [:])
        (progress, read, favorites, hidden, marks) = (s.progress, s.read, s.favorites, s.hidden ?? [:], s.marks ?? [:])
        save()
    }

    var recent: [MangaProgress] { progress.values.sorted { $0.updatedAt > $1.updatedAt } }
    var current: [MangaProgress] { recent.filter { $0.updatedAt > hidden[$0.id] ?? 0 } }
    func hide(_ id: String) { hidden[id] = progress[id]?.updatedAt; save() }
    /// All of a title, newest chapter first, is read.
    func finish(_ m: Manga, _ chapters: [MangaChapter]) {
        guard let last = chapters.first else { return }
        read[m.id, default: []].formUnion(chapters.map(\.id))
        record(m, last, page: 0, of: 1)
    }
    var loved: [MangaFavorite] { favorites.values.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) } }

    func record(_ m: Manga, _ c: MangaChapter, page: Int, of total: Int) {
        let done = page >= total - 1
        progress[m.id] = MangaProgress(id: m.id, title: m.title, cover: m.cover, sourceId: m.source, chapterId: c.id, chapterNumber: c.number,
                                       chapterLabel: c.title, page: min(page + 1, total), totalPages: total,
                                       updatedAt: (Date().timeIntervalSince1970 * 1000).rounded(), completed: done ? true : nil)
        if done { read[m.id, default: []].insert(c.id) }
        save()
        HarborSync.shared.edited(.manga, m.id)
    }
    func toggleFavorite(_ m: Manga) {
        if favorites[m.id] != nil { favorites[m.id] = nil } else {
            favorites[m.id] = MangaFavorite(id: m.id, title: m.title, altTitle: m.altTitle, cover: m.cover, sourceId: m.source,
                                            addedAt: (Date().timeIntervalSince1970 * 1000).rounded())
        }
        save()
        HarborSync.shared.edited(.mangafav, "f:" + m.id)
    }
    var allMarks: [MangaMark] { marks.values.sorted { $0.createdAt > $1.createdAt } }
    func marks(of id: String) -> [MangaMark] { allMarks.filter { $0.mangaId == id } }
    func mark(_ m: Manga, _ c: MangaChapter, page: Int, of total: Int) {
        guard marks.count < 300 else { return }
        let now = (Date().timeIntervalSince1970 * 1000).rounded()
        let id = "bm" + String(Int(now), radix: 36) + String(Int.random(in: 0..<1000), radix: 36)
        marks[id] = MangaMark(id: id, mangaId: m.id, title: m.title, cover: m.cover, sourceId: m.source, chapterId: c.id, chapterNumber: c.number, chapterLabel: c.title,
                              page: page + 1, totalPages: total, name: "\(c.title) · p\(page + 1)", createdAt: now)
        save()
        HarborSync.shared.edited(.mangafav, "b:" + id)
    }
    func rename(_ m: MangaMark, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, marks[m.id] != nil else { return }
        marks[m.id]?.name = name
        save()
        HarborSync.shared.edited(.mangafav, "b:" + m.id)
    }
    func unmark(_ m: MangaMark) {
        marks[m.id] = nil
        save()
        HarborSync.shared.edited(.mangafav, "b:" + m.id)
    }
    func adopt(marks m: [MangaMark], removed: Set<String>) {
        for x in m { var x = x; x.cover = x.cover ?? marks[x.id]?.cover; marks[x.id] = x }
        removed.forEach { marks[$0] = nil }
        save()
    }
    /// What the account knows. Progress is replaced only by newer progress.
    func adopt(progress p: [MangaProgress], read r: [String: Set<String>]) {
        for x in p where x.updatedAt > (progress[x.id]?.updatedAt ?? 0) {
            var x = x
            x.cover = x.cover ?? progress[x.id]?.cover
            progress[x.id] = x
        }
        read.merge(r) { $0.union($1) }
        save()
    }
    func adopt(favorites f: [MangaFavorite], removed: Set<String>) {
        for x in f { var x = x; x.cover = x.cover ?? favorites[x.id]?.cover; favorites[x.id] = x }
        removed.forEach { favorites[$0] = nil }
        save()
    }
}

/// CustomList in src/lib/custom-lists.ts.
struct MangaList: Codable, Hashable, Identifiable, Sendable {
    struct Item: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var type = "manga"
        var name: String
        var altTitle: String?
        var poster: String?
        var addedAt: Double
    }
    var id: String
    var name: String
    var description: String?
    var createdAt: Double
    var updatedAt: Double
    var order: Double?
    var items: [Item]
}

/// The user's own lists of manga.
@MainActor @Observable
final class MangaLists {
    static let shared = MangaLists()
    static let most = 24, mostItems = 100
    private(set) var lists: [MangaList] = []
    /// Titles taken out of a list whose removal the account has not seen yet.
    private(set) var taken: [String: Set<String>] = [:]
    /// The source of each title. The desktop's lists do not say it, so it stays on the phone.
    private var homes: [String: String] = [:]
    private struct Saved: Codable { var lists: [MangaList]; var taken: [String: Set<String>]; var homes: [String: String] }
    @ObservationIgnored private let file: String

    init(file: String = "manga-lists.json") {
        self.file = file
        load(file)
    }
    private func load(_ f: String) {
        let s = Files.load(Saved.self, f)
        (lists, taken, homes) = (s?.lists ?? [], s?.taken ?? [:], s?.homes ?? [:])
    }
    private func save() { Files.save(Saved(lists: lists, taken: taken, homes: homes), file) }
    func swap(from old: String, to new: String) {
        Files.save(Saved(lists: lists, taken: taken, homes: homes), old + "-" + file)
        load(new + "-" + file)
        save()
    }

    var sorted: [MangaList] { lists.sorted { ($0.order ?? .infinity, $1.updatedAt) < ($1.order ?? .infinity, $0.updatedAt) } }
    func holds(_ list: MangaList, _ id: String) -> Bool { list.items.contains { $0.id == id || $0.id.hasSuffix("::" + id) } }
    func home(of id: String) -> String? {
        homes[id] ?? MangaShelf.shared.progress[id]?.sourceId ?? MangaShelf.shared.favorites[id]?.sourceId ?? MangaID.split(id, nil)?.source
    }
    private static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }
    private func edit(_ id: String, _ change: (inout MangaList) -> Void) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        change(&lists[i])
        lists[i].updatedAt = Self.now
        save()
        HarborSync.shared.edited(.mangalists, id)
    }
    @discardableResult func create(_ name: String) -> MangaList? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, lists.count < Self.most else { return nil }
        let l = MangaList(id: UUID().uuidString.lowercased(), name: String(name.prefix(100)), createdAt: Self.now, updatedAt: Self.now, items: [])
        lists.append(l)
        save()
        HarborSync.shared.edited(.mangalists, l.id)
        return l
    }
    func rename(_ l: MangaList, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { edit(l.id) { $0.name = String(name.prefix(100)) } }
    }
    func delete(_ l: MangaList) {
        lists.removeAll { $0.id == l.id }
        taken[l.id] = nil
        save()
        HarborSync.shared.edited(.mangalists, l.id)
    }
    func toggle(_ m: Manga, in l: MangaList) {
        guard let now = lists.first(where: { $0.id == l.id }) else { return }
        if holds(now, m.id) { return now.items.filter { $0.id == m.id || $0.id.hasSuffix("::" + m.id) }.forEach { remove($0.id, from: l) } }
        guard now.items.count < Self.mostItems else { return }
        homes[m.id] = m.source
        taken[l.id]?.remove(m.id)
        edit(l.id) { $0.items.append(.init(id: m.id, name: m.title, altTitle: m.altTitle, poster: m.cover, addedAt: Self.now)) }
    }
    func remove(_ item: String, from l: MangaList) {
        taken[l.id, default: []].insert(item)
        edit(l.id) { $0.items.removeAll { $0.id == item } }
    }
    func adopt(_ new: [MangaList], removed: Set<String>) {
        for var l in new {
            let i = lists.firstIndex { $0.id == l.id }
            for (n, x) in l.items.enumerated() where x.poster == nil { l.items[n].poster = i.flatMap { lists[$0].items.first { $0.id == x.id }?.poster } }
            if let i { lists[i] = l } else { lists.append(l) }
            taken[l.id] = nil
        }
        lists.removeAll { removed.contains($0.id) }
        save()
    }
}

/// The desktop's "All sources" view puts the source in front of the id.
enum MangaID {
    static func split(_ id: String, _ source: String?) -> (id: String, source: String)? {
        if let r = id.range(of: "::"), !id[..<r.lowerBound].isEmpty { return (String(id[r.upperBound...]), String(id[..<r.lowerBound])) }
        return source.map { (id, $0) }
    }
}

/// The user's own Suwayomi server, through the same GraphQL calls the desktop app makes
/// (src/lib/manga/sources/suwayomi/graphql.ts). Harbor ships no manga sources.
struct Suwayomi: Hashable, Sendable {
    var base: String
    var user = ""
    var password = ""

    var headers: [String: String] {
        user.isEmpty ? [:] : ["Authorization": "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()]
    }
    /// customMangaId in src/lib/manga/sources.ts.
    var sourceId: String { Self.customId("suwayomi", base) }
    static func customId(_ kind: String, _ base: String) -> String {
        String("custom-\(kind)-\(base.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression).lowercased())".prefix(72))
    }
    struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }

    enum Query {
        static let sources = "query { sources { nodes { id name lang } } }"
        static let library = "query { mangas(condition: { inLibrary: true }) { nodes { id title thumbnailUrl author description sourceId } } }"
        static let browse = """
        mutation($source: LongString!, $type: FetchSourceMangaType!, $page: Int!, $query: String) {
          fetchSourceManga(input: { source: $source, type: $type, page: $page, query: $query }) {
            hasNextPage mangas { id title thumbnailUrl author description sourceId }
          }
        }
        """
        static let details = """
        mutation($id: Int!) { fetchManga(input: { id: $id }) { manga { id title thumbnailUrl author description sourceId status genre } } }
        """
        static let chapters = """
        query($id: Int!) { chapters(condition: { mangaId: $id }) { nodes { id name sourceOrder chapterNumber isRead lastPageRead } } }
        """
        static let fetchChapters = """
        mutation($id: Int!) { fetchChapters(input: { mangaId: $id }) { chapters { id name sourceOrder chapterNumber isRead lastPageRead } } }
        """
        static let pages = "mutation($id: Int!) { fetchChapterPages(input: { chapterId: $id }) { pages } }"
        static let progress = """
        mutation($id: Int!, $page: Int!, $read: Boolean!) {
          updateChapter(input: { id: $id, patch: { lastPageRead: $page, isRead: $read } }) { chapter { id } }
        }
        """
    }

    private func gql(_ query: String, _ variables: [String: Any] = [:]) async throws -> [String: Any] {
        guard let u = URL(string: base + "/api/graphql") else { throw URLError(.badURL) }
        let d = try await HTTP.postJSON(u, body: ["query": query, "variables": variables], headers: headers)
        let o = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        if let e = (o?["errors"] as? [[String: Any]])?.first { 
            // The server appends a Java stack trace; the first line is the message.
            let line = (e["message"] as? String)?.split(whereSeparator: \.isNewline).first.map(String.init)
            throw Failure(message: line ?? "The server reported an error.")
        }
        guard let data = o?["data"] as? [String: Any] else { throw Failure(message: "This does not look like a Suwayomi server.") }
        return data
    }
    private static func dig(_ o: [String: Any], _ path: String...) -> Any? {
        path.reduce(o as Any?) { ($0 as? [String: Any])?[$1] }
    }

    func sources() async throws -> [MangaSource] {
        let rows = Self.dig(try await gql(Query.sources), "sources", "nodes") as? [[String: Any]] ?? []
        return rows.compactMap { r in
            guard let id = r["id"] as? String, id != "0", let n = r["name"] as? String else { return nil }
            return .server(self, id: id, name: n, lang: r["lang"] as? String ?? "")
        }
    }
    func library() async throws -> [Manga] { manga(Self.dig(try await gql(Query.library), "mangas", "nodes")) }

    func browse(_ source: String, search: String = "", page: Int) async throws -> (items: [Manga], more: Bool) {
        var v: [String: Any] = ["source": source, "type": search.isEmpty ? "POPULAR" : "SEARCH", "page": page]
        if !search.isEmpty { v["query"] = search }
        let d = try await gql(Query.browse, v)
        return (manga(Self.dig(d, "fetchSourceManga", "mangas")), Self.dig(d, "fetchSourceManga", "hasNextPage") as? Bool ?? false)
    }
    /// The server's own number in a "source~manga" id.
    private static func number(_ m: Manga) throws -> Int {
        guard let n = m.id.split(separator: "~").last.flatMap({ Int($0) }) else { throw Failure(message: "This title is not on the server.") }
        return n
    }
    func details(_ m: Manga) async throws -> Manga {
        guard let o = Self.dig(try await gql(Query.details, ["id": try Self.number(m)]), "fetchManga", "manga") else { return m }
        return manga([o]).first ?? m
    }
    func chapters(_ m: Manga) async throws -> [MangaChapter] {
        let id = try Self.number(m)
        var rows = Self.dig(try await gql(Query.chapters, ["id": id]), "chapters", "nodes") as? [[String: Any]] ?? []
        if rows.isEmpty { rows = Self.dig(try await gql(Query.fetchChapters, ["id": id]), "fetchChapters", "chapters") as? [[String: Any]] ?? [] }
        return rows.sorted { ($0["sourceOrder"] as? Int ?? 0) > ($1["sourceOrder"] as? Int ?? 0) }.compactMap { r in
            guard let server = r["id"] as? Int, let order = r["sourceOrder"] as? Int else { return nil }
            return MangaChapter(id: "\(m.id)~\(order)", number: (r["chapterNumber"] as? NSNumber).map { $0.doubleValue.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US"))) },
                                title: r["name"] as? String ?? "Chapter", isRead: r["isRead"] as? Bool ?? false,
                                lastPage: r["lastPageRead"] as? Int ?? 0, serverId: server)
        }
    }
    func images(_ c: MangaChapter) async throws -> [URL] {
        let p = Self.dig(try await gql(Query.pages, ["id": c.serverId ?? 0]), "fetchChapterPages", "pages") as? [String] ?? []
        return p.compactMap(absolute)
    }
    func report(_ chapter: Int, page: Int, read: Bool) async { _ = try? await gql(Query.progress, ["id": chapter, "page": page, "read": read]) }

    private func absolute(_ s: String) -> URL? { URL(string: s.hasPrefix("http") ? s : base + s) }
    private func manga(_ any: Any?) -> [Manga] {
        (any as? [[String: Any]] ?? []).compactMap { r in
            guard let id = r["id"] as? Int, let t = r["title"] as? String else { return nil }
            let source = r["sourceId"] as? String ?? (r["sourceId"] as? NSNumber)?.stringValue ?? "0"
            return Manga(id: "\(source)~\(id)", source: sourceId, title: t, cover: (r["thumbnailUrl"] as? String).flatMap(absolute)?.absoluteString,
                         author: r["author"] as? String, summary: r["description"] as? String,
                         status: (r["status"] as? String).flatMap { $0 == "UNKNOWN" ? nil : $0.replacingOccurrences(of: "_", with: " ").capitalized }, genres: r["genre"] as? [String])
        }
    }

    static var saved: Suwayomi? {
        guard let b = UserDefaults.standard.string(forKey: "suwayomi.base"), !b.isEmpty else { return nil }
        return Suwayomi(base: b, user: UserDefaults.standard.string(forKey: "suwayomi.user") ?? "", password: Keychain.get("suwayomi.password") ?? "")
    }
    static func save(_ s: Suwayomi?) {
        UserDefaults.standard.set(s?.base, forKey: "suwayomi.base")
        UserDefaults.standard.set(s?.user, forKey: "suwayomi.user")
        Keychain.set(s?.password, "suwayomi.password")
    }
}
