import Foundation

struct Book: Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var author: String
    var summary: String?
    var cover: URL?
    var epub: URL?
}

/// Project Gutenberg through Gutendex, Harbor's built-in book source (src/lib/ebook/gutendex.ts).
enum Gutendex {
    private struct Page: Decodable { var next: String?; var results: LossyArray<Row> }
    private struct Row: Decodable {
        struct Author: Decodable { var name: String }
        var id: Int; var title: String; var authors: [Author]?; var formats: [String: String]?; var summaries: [String]?
    }
    static func books(search: String = "", page: Int = 1) async throws -> (books: [Book], more: Bool) {
        let q = search.trimmingCharacters(in: .whitespaces)
        let link = "https://gutendex.com/books/?page=\(page)" + (q.isEmpty ? "&languages=en" : "&search=\(HTTP.encode(q))")
        guard let u = URL(string: link) else { throw URLError(.badURL) }
        let p = try await HTTP.json(Page.self, u, maxAge: 86_400, timeout: 45)
        let books = p.results.values.compactMap { r -> Book? in
            guard let epub = r.formats?.first(where: { $0.key.hasPrefix("application/epub+zip") })?.value else { return nil }
            let cover = r.formats?.first { $0.key.hasPrefix("image/jpeg") }?.value
            return Book(id: "gutenberg-\(r.id)", title: r.title, author: (r.authors ?? []).map { flip($0.name) }.joined(separator: ", "),
                        summary: r.summaries?.first, cover: cover.flatMap(URL.init(string:)), epub: URL(string: epub))
        }
        return (books, p.next != nil)
    }
    static func flip(_ name: String) -> String {
        let p = name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return p.count == 2 ? "\(p[1]) \(p[0])" : name
    }
}

/// An EPUB unpacked to a folder: the chapters in reading order and their titles.
struct Epub: Sendable {
    struct Chapter: Hashable, Identifiable, Sendable { var id: Int; var title: String; var file: URL }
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
        if zip[path: "META-INF/rights.xml"] != nil { throw Failure.protected }
        guard let ce = zip[path: "META-INF/container.xml"],
              let opfPath = XMLNodes.parse(try zip.read(ce)).first(where: { $0.name == "rootfile" })?.attributes["full-path"],
              let oe = zip[path: opfPath] else { throw Failure.invalid }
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
        if let ncx = manifest.values.first(where: { $0.lowercased().hasSuffix(".ncx") }).map({ resolve($0, folder) }), let e = zip[path: ncx] {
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
            guard zip[path: path] != nil else { continue }
            chapters.append(Chapter(id: chapters.count, title: titles[path] ?? "Section \(chapters.count + 1)", file: root.appending(path: path)))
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
