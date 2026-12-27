import Foundation

/// An EPUB unpacked to a folder: the chapters in reading order and their titles.
struct Epub: Sendable {
    struct Chapter: Codable, Hashable, Identifiable, Sendable {
        var id: Int
        var title: String
        /// Below the book's folder: a page of the book, or one written here when a page holds several chapters.
        var name: String
        /// The desktop's address of the chapter, page and mark (src/lib/ebook/epub.ts).
        var path: String
        /// The book's own pages this chapter is made of.
        var pages: [String]
    }
    var title: String
    var root: URL
    var chapters: [Chapter]
    /// Chapter in which a mark ("page#mark") stands, for links inside the book.
    var marks: [String: Int]

    enum Failure: LocalizedError {
        case invalid, protected
        var errorDescription: String? {
            self == .protected ? "This book is copy-protected and cannot be opened here." : "This EPUB could not be read."
        }
    }

    func file(_ c: Chapter) -> URL { root.appending(path: c.name) }

    /// Where a link leads that was tapped in a chapter.
    func chapter(at link: URL, from i: Int) -> Int? {
        let base = root.standardizedFileURL.path + "/", target = link.standardizedFileURL.path
        guard target.hasPrefix(base), chapters.indices.contains(i) else { return nil }
        let name = String(target.dropFirst(base.count))
        let pages = name == chapters[i].name ? chapters[i].pages : [name]
        if let mark = link.fragment(percentEncoded: false), !mark.isEmpty {
            for p in pages { if let hit = marks[p + "#" + mark] { return hit } }
            if name == chapters[i].name { return i }
        }
        return chapters.firstIndex { $0.pages.contains(name) }
    }

    static func open(_ file: URL) throws -> Epub {
        let zip = try ZipArchive(url: file)
        if zip["META-INF/rights.xml"] != nil { throw Failure.protected }
        guard let ce = zip["META-INF/container.xml"],
              let opfPath = XMLNodes.parse(try zip.read(ce)).first(where: { $0.name == "rootfile" })?.attributes["full-path"],
              let oe = zip[opfPath] else { throw Failure.invalid }
        let opf = XMLNodes.parse(try zip.read(oe))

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
        let title = opf.first { $0.name == "title" }?.text ?? file.deletingPathExtension().lastPathComponent

        // Dividing a long book takes a moment, so the result is kept beside its pages.
        struct Kept: Codable { var chapters: [Chapter]; var marks: [String: Int] }
        let index = root.appending(path: ".chapters-1.json")
        if let d = try? Data(contentsOf: index), let k = try? JSONDecoder().decode(Kept.self, from: d) {
            return Epub(title: title, root: root, chapters: k.chapters, marks: k.marks)
        }

        struct Item { var path: String; var isNav: Bool; var isNCX: Bool }
        var manifest: [String: Item] = [:]
        for n in opf where n.name == "item" {
            guard let i = n.attributes["id"], let h = n.attributes["href"] else { continue }
            let p = Link(h, in: opfPath, title: "").path
            manifest[i] = Item(path: p, isNav: n.attributes["properties"]?.split(separator: " ").contains("nav") == true,
                               isNCX: n.attributes["media-type"] == "application/x-dtbncx+xml" || p.lowercased().hasSuffix(".ncx"))
        }
        let spine = opf.filter { $0.name == "itemref" }.compactMap { n in n.attributes["idref"].flatMap { manifest[$0] }.map { (item: $0, isLinear: n.attributes["linear"]?.lowercased() != "no") } }
            .filter { zip[$0.item.path] != nil }
        var pages = spine.filter { $0.isLinear && !$0.item.isNav }.map(\.item.path)
        if pages.isEmpty { pages = spine.map(\.item.path) }
        guard !pages.isEmpty else { throw Failure.invalid }

        func read(_ path: String) -> String? { zip[path].flatMap { try? zip.read($0) }.map(HTMLText.read) }
        let known = Set(pages.map { $0.lowercased() })
        var links: [Link] = []
        if let nav = manifest.values.first(where: \.isNav)?.path, let html = read(nav) { links = Link.contents(html, in: nav).filter { known.contains($0.path.lowercased()) } }
        if links.isEmpty, let ncx = manifest.values.first(where: \.isNCX)?.path, let e = zip[ncx] {
            links = Link.ncx(XMLNodes.parse(try zip.read(e)), in: ncx).filter { known.contains($0.path.lowercased()) }
        }
        let made = divide(pages, links, root: root, read: read)
        guard !made.chapters.isEmpty else { throw Failure.invalid }
        try? JSONEncoder().encode(Kept(chapters: made.chapters, marks: made.marks)).write(to: index)
        return Epub(title: title, root: root, chapters: made.chapters, marks: made.marks)
    }

    /// An entry of the table of contents.
    struct Link: Hashable {
        var path: String
        var mark: String
        var title: String

        init(_ href: String, in page: String, title: String) {
            let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            var folder = page.split(separator: "/").dropLast().map(String.init)
            for p in (parts[0].removingPercentEncoding ?? parts[0]).split(separator: "/") {
                if p == ".." { _ = folder.popLast() } else if p != "." { folder.append(String(p)) }
            }
            path = parts[0].isEmpty ? page : folder.joined(separator: "/")
            mark = parts.count > 1 ? parts[1].removingPercentEncoding ?? parts[1] : ""
            self.title = title
        }
        static func ncx(_ nodes: [XMLNodes.Node], in page: String) -> [Link] {
            var label = ""
            return nodes.compactMap { n in
                if n.name == "text" { label = n.text }
                guard n.name == "content", let src = n.attributes["src"], !label.isEmpty else { return nil }
                return Link(src, in: page, title: tidy(label))
            }
        }
        /// The table of contents of an EPUB 3; its lists of printed pages and landmarks are not chapters.
        static func contents(_ html: String, in page: String) -> [Link] {
            func all(_ pattern: String, _ s: String) -> [[String]] {
                guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
                return r.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } }
            }
            return all("<nav\\b([^>]*)>(.*?)</nav>", html).filter { !all("(epub:type|role)\\s*=\\s*[\"'][^\"']*\\b(toc|doc-toc)\\b", $0[1]).isEmpty }.flatMap { nav in
                all("<a\\b[^>]*?href\\s*=\\s*[\"']([^\"']*)[\"'][^>]*>(.*?)</a>", nav[2]).compactMap { a in
                    let title = tidy(HTMLText.decode(a[2].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)))
                    return title.isEmpty || a[1].contains("://") ? nil : Link(HTMLText.decode(a[1]), in: page, title: title)
                }
            }
        }
        private static func tidy(_ s: String) -> String {
            s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        }
    }

    /// Cuts the pages where the table of contents points, as parseEpub on the desktop does. Many books, Project
    /// Gutenberg's among them, keep several chapters in one page or spread one chapter over two.
    static func divide(_ pages: [String], _ links: [Link], root: URL, read: (String) -> String?) -> (chapters: [Chapter], marks: [String: Int]) {
        struct Draft { var title: String; var path: String; var parts: [(page: String, piece: Markup.Piece?)] }
        var drafts: [Draft] = [], marks: [String: Int] = [:], cut: [String: Markup] = [:]
        for page in pages {
            guard let html = read(page) else { continue }
            let own = links.filter { $0.path.lowercased() == page.lowercased() }
            func heading() -> String { Markup.heading(html) ?? "Section \(drafts.count + 1)" }
            guard !links.isEmpty else {
                drafts.append(Draft(title: heading(), path: page, parts: [(page, nil)]))
                continue
            }
            let m = Markup(html, marks: own.map(\.mark))
            cut[page] = m
            let isWhole = m.pieces.filter(\.hasContent).count == 1
            var isFirst = true
            for piece in m.pieces where piece.hasContent {
                // A page that is not divided stays the file it is.
                let part: (page: String, piece: Markup.Piece?) = (page, isWhole ? nil : piece)
                if let i = piece.link {
                    drafts.append(Draft(title: own[i].title, path: page + "#" + HTTP.encode(own[i].mark), parts: [part]))
                } else if let last = drafts.last?.parts.last?.page, isFirst, !m.startsWithHeading, folder(last) == folder(page) {
                    // The rest of a chapter that began on an earlier page.
                    drafts[drafts.count - 1].parts.append(part)
                } else {
                    drafts.append(Draft(title: heading(), path: page + "#", parts: [part]))
                }
                isFirst = false
                for mark in piece.marks { marks[page + "#" + mark] = drafts.count - 1 }
            }
        }
        let chapters = drafts.enumerated().compactMap { i, d -> Chapter? in
            var name = d.parts[0].page
            if d.parts.count > 1 || d.parts[0].piece != nil {
                guard let shell = cut[d.parts[0].page] else { return nil }
                let content = d.parts.compactMap { p -> String? in p.piece?.html ?? read(p.page).flatMap { Markup($0, marks: []).pieces.first?.html } }
                name = (folder(name).isEmpty ? "" : folder(name) + "/") + "harbor-chapter-\(i + 1).html"
                guard (try? Data(shell.page(content.joined(separator: "\n")).utf8).write(to: root.appending(path: name))) != nil else { return nil }
            }
            return Chapter(id: i, title: d.title, name: name, path: d.path, pages: d.parts.map(\.page).reduce(into: []) { if $0.last != $1 { $0.append($1) } })
        }
        return chapters.count == drafts.count ? (chapters, marks) : (chapters, [:])
    }
    private static func folder(_ path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }
}

/// A page cut at given marks. Elements that are open at a cut are closed before it and opened again after it.
struct Markup {
    struct Piece {
        /// Position in the list of marks; nil for what stands before the first one.
        var link: Int?
        var html: String
        var marks: [String]
        var hasContent: Bool
    }
    private(set) var pieces: [Piece] = []
    private(set) var startsWithHeading = false
    private var root = "<html>", head = "", body = "<body>"

    private static let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    init(_ source: String, marks wanted: [String]) {
        struct Open { var name: String; var tag: [UInt8]; var start: Int }
        struct Cut { var at: Int; var link: Int?; var open: [Open] }
        let s = Array(source.utf8), n = s.count, links = Dictionary(wanted.enumerated().map { ($1, $0) }) { a, _ in a }
        var out: [UInt8] = [], stack: [Open] = [], cuts = [Cut(at: 0, link: links[""], open: [])]
        // Where something readable stands, and where the marks are.
        var filled: [Int] = [], ids: [(id: String, at: Int)] = []
        var i = 0, inBody = false, hasBody = false, headStart: Int?
        out.reserveCapacity(n)
        func find(_ text: String, from: Int) -> Int? {
            let t = Array(text.utf8)
            guard n >= t.count, from <= n - t.count else { return nil }
            return (from...(n - t.count)).first { p in s[p] | 0x20 == t[0] | 0x20 && (0..<t.count).allSatisfy { s[p + $0] | 0x20 == t[$0] | 0x20 } }
        }
        while i < n {
            guard s[i] == 60 else {
                let from = i
                while i < n, s[i] != 60 { i += 1 }
                if inBody, s[from..<i].contains(where: { $0 > 32 }) {
                    if filled.isEmpty { startsWithHeading = stack.contains { $0.name == "h1" || $0.name == "h2" } }
                    filled.append(out.count)
                }
                out += s[from..<i]
                continue
            }
            if i + 1 < n, s[i + 1] == 33 || s[i + 1] == 63 {
                let isComment = i + 3 < n && s[i + 2] == 45 && s[i + 3] == 45
                i = (find(isComment ? "-->" : ">", from: i + 2) ?? n) + (isComment ? 3 : 1)
                continue
            }
            var end = i + 1, quote: UInt8 = 0
            while end < n, quote != 0 || s[end] != 62 {
                if quote != 0 { if s[end] == quote { quote = 0 } } else if s[end] == 34 || s[end] == 39 { quote = s[end] }
                end += 1
            }
            guard end < n else { break }
            let isEnd = s[i + 1] == 47
            var p = i + (isEnd ? 2 : 1)
            let nameStart = p
            while p < end, s[p] > 32, s[p] != 47 { p += 1 }
            let name = String(decoding: s[nameStart..<p], as: UTF8.self).lowercased()
            let tag = Array(s[i...end])
            i = end + 1
            // A sign that is not a tag, as in "a < b".
            guard let c = name.utf8.first, (97...122).contains(c) else { out += tag; continue }
            switch name {
            case "html": if !isEnd { root = String(decoding: tag, as: UTF8.self) }; continue
            case "head": if isEnd { if let h = headStart { head = String(decoding: out[h...], as: UTF8.self); out.removeAll(keepingCapacity: true); headStart = nil } } else if tag[tag.count - 2] != 47 { headStart = out.count }; continue
            case "body": if isEnd { inBody = false } else { inBody = true; hasBody = true; body = String(decoding: tag, as: UTF8.self); out.removeAll(keepingCapacity: true) }; continue
            default: break
            }
            if isEnd {
                out += tag
                if let k = stack.lastIndex(where: { $0.name == name }) { stack.removeSubrange(k...) }
                continue
            }
            if inBody {
                for id in Self.ids(tag, isAnchor: name == "a") {
                    ids.append((id, out.count))
                    guard let link = links[id], !cuts.contains(where: { $0.link == link }), !stack.contains(where: { $0.name == "nav" || $0.name == "svg" }) else { continue }
                    // A mark inside a heading belongs to the whole heading.
                    let k = stack.firstIndex { Self.headings.contains($0.name) } ?? stack.count
                    let at = k < stack.count ? stack[k].start : out.count, last = cuts[cuts.count - 1]
                    // Two entries for one place are one chapter.
                    if at > last.at || (at == last.at && last.link == nil) { cuts.append(Cut(at: at, link: link, open: Array(stack.prefix(k)))) }
                }
                if name == "img" || name == "image" || name == "video" { filled.append(out.count) }
            }
            if tag[tag.count - 2] == 47, !Self.void.contains(name) {
                // HTML does not know <a/>; it would leave the element open.
                out += tag.dropLast(2)
                out += Array("></\(name)>".utf8)
                continue
            }
            let start = out.count
            out += tag
            if Self.void.contains(name) { continue }
            if name == "script" || name == "style" {
                let close = find("</" + name, from: i) ?? n
                let stop = (close..<n).first { s[$0] == 62 }.map { $0 + 1 } ?? n
                out += s[i..<stop]
                i = stop
                continue
            }
            stack.append(Open(name: name, tag: tag, start: start))
        }
        guard hasBody else {
            pieces = [Piece(link: wanted.isEmpty ? nil : 0, html: source, marks: [], hasContent: true)]
            return
        }
        // An entry whose mark is missing still names the page.
        if cuts.count == 1, cuts[0].link == nil, !wanted.isEmpty { cuts[0].link = 0 }
        for (k, c) in cuts.enumerated() {
            let next = k + 1 < cuts.count ? cuts[k + 1] : nil
            let stop = next?.at ?? out.count
            var html: [UInt8] = []
            for o in c.open { html += o.tag }
            html += out[c.at..<stop]
            for o in (next?.open ?? []).reversed() { html += Array("</\(o.name)>".utf8) }
            pieces.append(Piece(link: c.link, html: String(decoding: html, as: UTF8.self), marks: ids.filter { $0.at >= c.at && $0.at < stop }.map(\.id),
                                hasContent: filled.contains { $0 >= c.at && $0 < stop }))
        }
    }

    /// The page with other content between its own head and end.
    func page(_ content: String) -> String { "<!DOCTYPE html>\n\(root)<head><meta charset=\"utf-8\">\(head)</head>\(body)\n\(content)\n</body></html>" }

    static func heading(_ html: String) -> String? {
        for t in ["h1", "h2", "h3", "title"] {
            guard let r = html.range(of: "<\(t)(\\s[^>]*)?>[\\s\\S]*?</\(t)>", options: [.regularExpression, .caseInsensitive]) else { continue }
            let text = HTMLText.decode(html[r].replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return text }
        }
        return nil
    }

    private static func ids(_ tag: [UInt8], isAnchor: Bool) -> [String] {
        var out: [String] = [], p = 1
        while p < tag.count, tag[p] > 32 { p += 1 }
        while p < tag.count {
            while p < tag.count, tag[p] <= 32 || tag[p] == 47 { p += 1 }
            let from = p
            while p < tag.count, tag[p] > 32, tag[p] != 61, tag[p] != 62 { p += 1 }
            let name = String(decoding: tag[from..<p], as: UTF8.self).lowercased()
            while p < tag.count, tag[p] <= 32 { p += 1 }
            guard p < tag.count, tag[p] == 61 else { if p == from { p += 1 }; continue }
            p += 1
            while p < tag.count, tag[p] <= 32 { p += 1 }
            guard p < tag.count else { break }
            let quote = tag[p] == 34 || tag[p] == 39 ? tag[p] : 0
            if quote != 0 { p += 1 }
            let start = p
            while p < tag.count, quote != 0 ? tag[p] != quote : tag[p] > 32 && tag[p] != 62 { p += 1 }
            if name == "id" || name == "xml:id" || (isAnchor && name == "name") {
                let id = HTMLText.decode(String(decoding: tag[start..<p], as: UTF8.self))
                if !id.isEmpty, !out.contains(id) { out.append(id) }
            }
            p += 1
        }
        return out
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
