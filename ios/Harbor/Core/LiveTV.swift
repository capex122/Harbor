import Foundation
import Observation

struct Channel: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var group: String
    var logo: String?
    var url: String
    var tvgId: String?
    var headers: [String: String] = [:]
}

struct Programme: Codable, Hashable, Sendable {
    var title: String
    var start: Date
    var end: Date
}

struct Playlist: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case m3u, xtream }
    var id = UUID().uuidString
    var name: String
    var kind: Kind
    /// Playlist link, or the Xtream server. The Xtream login is in the keychain.
    var url: String
    var username: String?
    var refreshed: Date?
}

/// A port of src/lib/iptv/m3u.ts.
enum M3U {
    struct Result: Sendable { var channels: [Channel]; var guide: String? }

    static func parse(_ text: String, base: String) -> Result {
        var out: [Channel] = []
        var guide: String?
        var name: String?
        var attrs: [String: String] = [:]
        var headers: [String: String] = [:]
        var sticky = ""
        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))
            if line.isEmpty { return }
            if line.hasPrefix("#EXTM3U") {
                let a = attributes(line)
                guide = (a["url-tvg"] ?? a["x-tvg-url"])?.split(separator: ",").first.map(String.init)
            } else if line.hasPrefix("#EXTINF:") {
                attrs = attributes(line)
                headers = [:]
                name = title(line)
            } else if line.hasPrefix("#EXTGRP:") {
                sticky = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#EXTVLCOPT:") {
                option(String(line.dropFirst(11)), &headers)
            } else if !line.hasPrefix("#") {
                let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 { parts[1].split(separator: "&").forEach { option(String($0), &headers) } }
                let label = [name, attrs["tvg-name"]].compactMap { $0 }.first { !$0.isEmpty } ?? "Channel \(out.count + 1)"
                let group = attrs["group-title"].flatMap { $0.isEmpty ? nil : $0 } ?? (sticky.isEmpty ? "Other" : sticky)
                if parts[0].contains("://"), !label.allSatisfy({ "#=-*_ |•─".contains($0) }) {
                    out.append(Channel(id: "\(base)|\(out.count)|\(label)", name: label, group: group,
                                       logo: attrs["tvg-logo"].flatMap { $0.isEmpty ? nil : $0 }, url: parts[0],
                                       tvgId: attrs["tvg-id"].flatMap { $0.isEmpty ? nil : $0 }, headers: headers))
                }
                name = nil
                attrs = [:]
                headers = [:]
            }
        }
        return Result(channels: out, guide: guide)
    }

    /// key="value" pairs, read by hand: a regex over 50,000 lines is slow on a phone.
    static func attributes(_ line: String) -> [String: String] {
        var out: [String: String] = [:]
        var rest = Substring(line)
        while let eq = rest.range(of: "=\"") {
            let key = rest[..<eq.lowerBound].split(whereSeparator: { $0 == " " || $0 == "," || $0 == ":" }).last.map { $0.lowercased() } ?? ""
            let after = rest[eq.upperBound...]
            guard let close = after.firstIndex(of: "\"") else { break }
            out[key] = String(after[..<close])
            rest = after[after.index(after: close)...]
        }
        return out
    }

    /// The text after the first comma outside quotes.
    private static func title(_ line: String) -> String {
        var quoted = false
        for i in line.indices {
            if line[i] == "\"" { quoted.toggle() }
            if line[i] == ",", !quoted { return line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) }
        }
        return ""
    }

    private static func option(_ s: String, _ headers: inout [String: String]) {
        let kv = s.split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { return }
        let value = kv[1].removingPercentEncoding ?? kv[1]
        switch kv[0].lowercased().trimmingCharacters(in: .whitespaces) {
        case "http-user-agent", "user-agent": headers["User-Agent"] = value
        case "http-referrer", "http-referer", "referer", "referrer": headers["Referer"] = value
        case "http-origin", "origin": headers["Origin"] = value
        default: break
        }
    }
}

/// XMLTV, read as a stream and cut to the coming day for channels the playlist has.
final class XMLTV: NSObject, XMLParserDelegate {
    private var wanted: Set<String>
    private let from: Date, to: Date
    private var out: [String: [Programme]] = [:]
    private var channel: String?, start: Date?, end: Date?, text = "", inTitle = false
    private let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss Z"
        return f
    }()

    private init(_ wanted: Set<String>, now: Date) {
        self.wanted = wanted
        from = now.addingTimeInterval(-3 * 3600)
        to = now.addingTimeInterval(24 * 3600)
    }

    static func parse(_ data: Data, channels: Set<String>, now: Date = Date()) -> [String: [Programme]] {
        let d = XMLTV(channels, now: now)
        let p = XMLParser(data: data)
        p.delegate = d
        p.parse()
        return d.out.mapValues { $0.sorted { $0.start < $1.start } }
    }

    private func date(_ s: String?) -> Date? {
        guard let s, s.count >= 14 else { return nil }
        return format.date(from: s.count == 14 ? s + " +0000" : s)
    }
    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        if e == "programme" {
            channel = nil
            guard let id = a["channel"], wanted.contains(id), let s = date(a["start"]), let t = date(a["stop"]), t > from, s < to else { return }
            channel = id; start = s; end = t; text = ""
        } else if e == "title", channel != nil, text.isEmpty { inTitle = true }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { if inTitle { text += s } }
    func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "title" { inTitle = false }
        if e == "programme", let channel, let start, let end {
            out[channel, default: []].append(Programme(title: text.trimmingCharacters(in: .whitespacesAndNewlines), start: start, end: end))
            self.channel = nil
        }
    }
}

@MainActor @Observable
final class LiveStore {
    static let shared = LiveStore()
    private(set) var playlists: [Playlist] = Files.load([Playlist].self, "playlists.json") ?? []
    private(set) var channels: [Channel] = []
    private(set) var groups: [String] = []
    private(set) var favorites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "live.favorites") ?? [])
    private(set) var guide: [String: [Programme]] = [:]
    private(set) var isLoading = false
    var error: String?
    @ObservationIgnored private var loaded = false

    func start() async {
        guard !loaded else { return }
        loaded = true
        await reload(force: false)
    }

    func add(name: String, kind: Playlist.Kind, url: String, username: String, password: String) async {
        var link = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !link.lowercased().hasPrefix("http") { link = "http://" + link }
        while kind == .xtream, link.hasSuffix("/") { link.removeLast() }
        let p = Playlist(name: name.isEmpty ? (URL(string: link)?.host() ?? "Playlist") : name, kind: kind, url: link,
                         username: kind == .xtream ? username : nil)
        if kind == .xtream { Keychain.set(password, "xtream.\(p.id)") }
        playlists.append(p)
        Files.save(playlists, "playlists.json")
        await reload(force: false)
    }

    func remove(_ p: Playlist) {
        playlists.removeAll { $0.id == p.id }
        Keychain.set(nil, "xtream.\(p.id)")
        Files.save(playlists, "playlists.json")
        try? FileManager.default.removeItem(at: Files.support.appending(path: "channels-\(p.id).json"))
        Task { await reload(force: false) }
    }

    func toggleFavorite(_ c: Channel) {
        let k = Self.favoriteKey(c)
        if favorites.remove(k) == nil { favorites.insert(k) }
        UserDefaults.standard.set(Array(favorites), forKey: "live.favorites")
    }
    func isFavorite(_ c: Channel) -> Bool { favorites.contains(Self.favoriteKey(c)) }
    private static func favoriteKey(_ c: Channel) -> String { "\(c.group)|\(c.name)" }

    /// Channel lists are kept on disk and refreshed once a day, or when the user pulls down.
    func reload(force: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        var all: [Channel] = []
        for (i, p) in playlists.enumerated() {
            let file = "channels-\(p.id).json"
            let fresh = p.refreshed.map { Date().timeIntervalSince($0) < 86_400 } ?? false
            if fresh, !force, let saved = await Task.detached(operation: { Files.load([Channel].self, file) }).value {
                all += saved
                continue
            }
            do {
                let list = try await Self.fetch(p, password: Keychain.get("xtream.\(p.id)") ?? "")
                all += list
                await Task.detached { Files.save(list, file) }.value
                if playlists.indices.contains(i), playlists[i].id == p.id { playlists[i].refreshed = Date() }
                Files.save(playlists, "playlists.json")
            } catch {
                if let saved = Files.load([Channel].self, file) { all += saved }
                self.error = "\(p.name): \(error.localizedDescription)"
            }
        }
        channels = all
        var seen = Set<String>()
        groups = all.map(\.group).filter { seen.insert($0).inserted }
    }

    private nonisolated static func fetch(_ p: Playlist, password: String) async throws -> [Channel] {
        guard let url = URL(string: p.url) else { throw URLError(.badURL) }
        switch p.kind {
        case .m3u:
            let data = try Inflate.gunzip(try await HTTP.get(url, timeout: 60))
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let r = M3U.parse(text, base: p.id)
            guard !r.channels.isEmpty else { throw PlaylistError.empty }
            UserDefaults.standard.set(r.guide, forKey: "guide.\(p.id)")
            return r.channels
        case .xtream:
            let user = p.username ?? ""
            func api(_ action: String) -> URL? {
                URL(string: "\(p.url)/player_api.php?username=\(HTTP.encode(user))&password=\(HTTP.encode(password))&action=\(action)")
            }
            guard let cu = api("get_live_categories"), let su = api("get_live_streams") else { throw URLError(.badURL) }
            async let cats = HTTP.json(LossyArray<XtreamCategory>.self, cu, timeout: 40)
            async let streams = HTTP.json(LossyArray<XtreamStream>.self, su, timeout: 60)
            let names = Dictionary(try await cats.values.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let list = try await streams.values
            guard !list.isEmpty else { throw PlaylistError.empty }
            return list.map {
                Channel(id: "\(p.id)|\($0.id)", name: $0.name, group: $0.category.flatMap { names[$0] } ?? "Other", logo: $0.icon,
                        url: "\(p.url)/live/\(HTTP.encode(user))/\(HTTP.encode(password))/\($0.id).m3u8", tvgId: $0.epg)
            }
        }
    }

    enum PlaylistError: LocalizedError {
        case empty
        var errorDescription: String? { "No channels were found. Check the link and the login." }
    }
    struct XtreamCategory: Decodable {
        var id: String, name: String
        enum CodingKeys: String, CodingKey { case category_id, category_name }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            id = c.flexString(.category_id) ?? ""
            name = c.flexString(.category_name) ?? "Other"
        }
    }
    struct XtreamStream: Decodable {
        var id: Int, name: String, icon: String?, epg: String?, category: String?
        enum CodingKeys: String, CodingKey { case stream_id, name, stream_icon, epg_channel_id, category_id }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            guard let n = c.flexInt(.stream_id) else {
                throw DecodingError.dataCorruptedError(forKey: .stream_id, in: c, debugDescription: "no id")
            }
            id = n
            name = c.flexString(.name) ?? "Channel \(n)"
            icon = c.flexString(.stream_icon)
            epg = c.flexString(.epg_channel_id)
            category = c.flexString(.category_id)
        }
    }

    /// The guide can be tens of megabytes, so it is only fetched when the user asks for it.
    func loadGuide() async {
        isLoading = true
        defer { isLoading = false }
        let ids = Set(channels.compactMap(\.tvgId))
        for p in playlists {
            let link = p.kind == .m3u ? UserDefaults.standard.string(forKey: "guide.\(p.id)")
                : "\(p.url)/xmltv.php?username=\(HTTP.encode(p.username ?? ""))&password=\(HTTP.encode(Keychain.get("xtream.\(p.id)") ?? ""))"
            guard let link, let url = URL(string: link) else { continue }
            do {
                let data = try await HTTP.get(url, maxAge: 12 * 3600, timeout: 90)
                let g = try await Task.detached { XMLTV.parse(try Inflate.gunzip(data), channels: ids) }.value
                guide.merge(g) { _, new in new }
            } catch { self.error = "Guide: \(error.localizedDescription)" }
        }
        if guide.isEmpty, error == nil { error = "Your playlist does not come with a TV guide." }
    }

    func now(_ c: Channel) -> Programme? {
        guard let id = c.tvgId, let list = guide[id] else { return nil }
        let t = Date()
        return list.first { $0.start <= t && t < $0.end }
    }
}
