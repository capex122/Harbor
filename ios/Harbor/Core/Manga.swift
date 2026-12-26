import Foundation

struct Manga: Hashable, Identifiable, Sendable {
    var id: Int
    var title: String
    var thumbnail: URL?
    var author: String?
    var summary: String?
}
struct MangaChapter: Hashable, Identifiable, Sendable {
    var id: Int
    var title: String
    var isRead: Bool
    var lastPage: Int
}
struct MangaSource: Hashable, Identifiable, Sendable { var id: String; var name: String; var lang: String }

/// The user's own Suwayomi server, through the same GraphQL calls the desktop app makes
/// (src/lib/manga/sources/suwayomi/graphql.ts). Harbor ships no manga sources.
struct Suwayomi: Sendable {
    var base: String
    var user = ""
    var password = ""

    var headers: [String: String] {
        user.isEmpty ? [:] : ["Authorization": "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()]
    }
    struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }

    enum Query {
        static let sources = "query { sources { nodes { id name lang } } }"
        static let library = "query { mangas(condition: { inLibrary: true }) { nodes { id title thumbnailUrl author description } } }"
        static let browse = """
        mutation($source: LongString!, $type: FetchSourceMangaType!, $page: Int!, $query: String) {
          fetchSourceManga(input: { source: $source, type: $type, page: $page, query: $query }) {
            hasNextPage mangas { id title thumbnailUrl author description }
          }
        }
        """
        static let details = """
        mutation($id: Int!) { fetchManga(input: { id: $id }) { manga { id title thumbnailUrl author description } } }
        """
        static let chapters = """
        query($id: Int!) { chapters(condition: { mangaId: $id }) { nodes { id name sourceOrder isRead lastPageRead } } }
        """
        static let fetchChapters = """
        mutation($id: Int!) { fetchChapters(input: { mangaId: $id }) { chapters { id name sourceOrder isRead lastPageRead } } }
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
            return MangaSource(id: id, name: n, lang: r["lang"] as? String ?? "")
        }
    }
    func library() async throws -> [Manga] { manga(Self.dig(try await gql(Query.library), "mangas", "nodes")) }

    func browse(_ s: MangaSource, search: String = "", page: Int) async throws -> (items: [Manga], more: Bool) {
        var v: [String: Any] = ["source": s.id, "type": search.isEmpty ? "POPULAR" : "SEARCH", "page": page]
        if !search.isEmpty { v["query"] = search }
        let d = try await gql(Query.browse, v)
        return (manga(Self.dig(d, "fetchSourceManga", "mangas")), Self.dig(d, "fetchSourceManga", "hasNextPage") as? Bool ?? false)
    }
    func details(_ m: Manga) async throws -> Manga {
        guard let o = Self.dig(try await gql(Query.details, ["id": m.id]), "fetchManga", "manga") else { return m }
        return manga([o]).first ?? m
    }
    func chapters(_ m: Manga) async throws -> [MangaChapter] {
        var rows = Self.dig(try await gql(Query.chapters, ["id": m.id]), "chapters", "nodes") as? [[String: Any]] ?? []
        if rows.isEmpty { rows = Self.dig(try await gql(Query.fetchChapters, ["id": m.id]), "fetchChapters", "chapters") as? [[String: Any]] ?? [] }
        return rows.sorted { ($0["sourceOrder"] as? Int ?? 0) > ($1["sourceOrder"] as? Int ?? 0) }.compactMap { r in
            guard let id = r["id"] as? Int else { return nil }
            return MangaChapter(id: id, title: r["name"] as? String ?? "Chapter", isRead: r["isRead"] as? Bool ?? false,
                                lastPage: r["lastPageRead"] as? Int ?? 0)
        }
    }
    func pages(_ c: MangaChapter) async throws -> [URL] {
        let p = Self.dig(try await gql(Query.pages, ["id": c.id]), "fetchChapterPages", "pages") as? [String] ?? []
        return p.compactMap(absolute)
    }
    func report(_ chapter: Int, page: Int, read: Bool) async { _ = try? await gql(Query.progress, ["id": chapter, "page": page, "read": read]) }

    private func absolute(_ s: String) -> URL? { URL(string: s.hasPrefix("http") ? s : base + s) }
    private func manga(_ any: Any?) -> [Manga] {
        (any as? [[String: Any]] ?? []).compactMap { r in
            guard let id = r["id"] as? Int, let t = r["title"] as? String else { return nil }
            return Manga(id: id, title: t, thumbnail: (r["thumbnailUrl"] as? String).flatMap(absolute),
                         author: r["author"] as? String, summary: r["description"] as? String)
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
