import Foundation
import os

/// Turns a torrent source into a direct link through the user's own account at a debrid service, which is how the
/// desktop plays most 4K and 1080p sources (src/lib/debrid). Nothing is downloaded as a torrent on the phone.
///
/// The desktop keeps these keys out of the Harbor account on purpose, so they are entered here once. They stay in the
/// keychain and go only to the service they belong to.
struct Debrid {
    enum Service: String, CaseIterable, Identifiable, Hashable {
        case realDebrid = "rdKey", torBox = "tbKey", allDebrid = "adKey", premiumize = "pmKey", debridLink = "dlKey"
        var id: String { rawValue }
        var title: String {
            switch self { case .realDebrid: "Real-Debrid"; case .torBox: "TorBox"; case .allDebrid: "AllDebrid"; case .premiumize: "Premiumize"; case .debridLink: "Debrid-Link" }
        }
        var key: String {
            get { Debrid.keys.withLock { $0[self] } ?? "" }
            nonmutating set {
                let k = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                Debrid.keys.withLock { $0[self] = k }
                Keychain.set(k, "key." + rawValue)
            }
        }
        fileprivate var base: String {
            switch self {
            case .realDebrid: "https://api.real-debrid.com/rest/1.0"
            case .torBox: "https://api.torbox.app/v1/api"
            case .allDebrid: "https://api.alldebrid.com/v4"
            case .premiumize: "https://www.premiumize.me/api"
            case .debridLink: "https://debrid-link.com/api/v2"
            }
        }
    }
    struct Failure: LocalizedError, Equatable {
        var message: String
        var errorDescription: String? { message }
    }
    struct File: Equatable { var name: String; var size: Int64; var ref: String }
    /// What to look for in a torrent that holds more than one file.
    struct Want { var file: String?; var index: Int?; var season: Int?; var episode: Int? }
    typealias JSON = [String: Any]

    var service: Service
    var key: String
    var pause: Duration = .milliseconds(800)
    /// Replaced by the tests.
    var send: (URLRequest) async throws -> (Int, Data) = { r in
        let (d, response) = try await HTTP.session.data(for: r)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, d)
    }

    /// Read once: a list of sources asks for them hundreds of times.
    private static let keys = OSAllocatedUnfairLock(initialState: Dictionary(uniqueKeysWithValues: Service.allCases.map { ($0, Keychain.get("key." + $0.rawValue) ?? "") }))
    static var mine: [Debrid] { Service.allCases.compactMap { s in s.key.isEmpty ? nil : Debrid(service: s, key: s.key) } }

    // MARK: Requests

    private func call(_ method: String = "GET", _ path: String, _ fields: [(String, String)] = [], timeout: TimeInterval = 20) async throws -> Any {
        let body = fields.map { "\(HTTP.encode($0.0))=\(HTTP.encode($0.1))" }.joined(separator: "&")
        var link = service.base + path
        func add(_ q: String) { if !q.isEmpty { link += (link.contains("?") ? "&" : "?") + q } }
        if method == "GET" { add(body) }
        if service == .premiumize { add("apikey=" + HTTP.encode(key)) }
        if service == .allDebrid { add("agent=Harbor") }
        guard let u = URL(string: link) else { throw URLError(.badURL) }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if service != .premiumize { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if method == "POST" {
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(body.utf8)
        }
        let (status, data) = try await send(r)
        let any = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) ?? JSON()
        return try read(status, any)
    }

    /// Every service wraps its answers and errors differently.
    private func read(_ status: Int, _ any: Any) throws -> Any {
        let o = any as? JSON ?? [:]
        let nested = o["error"] as? JSON
        let code = nested?["code"] as? String ?? o["error"] as? String ?? ""
        let text = nested?["message"] as? String ?? o["message"] as? String ?? o["detail"] as? String ?? code
        let failed = !(200..<300).contains(status) || o["status"] as? String == "error" || o["success"] as? Bool == false
        if failed {
            let all = "\(code) \(text)".lowercased()
            let says = { (words: [String]) in words.contains { all.contains($0) } }
            if says(["premium", "subscription", "plan_restricted"]) { throw Failure(message: "Your \(service.title) subscription does not allow this.") }
            if status == 401 || status == 403 || says(["bad_token", "badtoken", "auth_", "not logged in", "invalid api", "apikey"]) { throw Failure(message: "\(service.title) did not accept your key. Check it in Settings.") }
            if status == 429 { throw Failure(message: "\(service.title) asks to wait a moment before the next try.") }
            throw Failure(message: "\(service.title) refused this source\(text.isEmpty ? "" : " (\(text))").")
        }
        switch service {
        case .realDebrid, .premiumize: return any
        case .torBox, .allDebrid: return o["data"] ?? JSON()
        case .debridLink: return o["value"] ?? JSON()
        }
    }

    /// Who the key belongs to, to check it in Settings.
    func account() async throws -> String {
        let path = switch service { case .realDebrid: "/user"; case .torBox: "/user/me"; case .allDebrid: "/user"; case .premiumize: "/account/info"; case .debridLink: "/account/infos" }
        var o = try await call("GET", path) as? JSON ?? [:]
        if service == .allDebrid { o = o["user"] as? JSON ?? [:] }
        func number(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
        let isPaid = switch service {
        case .realDebrid: number("premium") > 0
        case .torBox: number("plan") > 0
        case .allDebrid: o["isPremium"] as? Bool == true
        case .premiumize: number("premium_until") > Date().timeIntervalSince1970
        case .debridLink: number("accountType") > 0 || number("premiumLeft") > 0
        }
        return isPaid ? "Works" : "No active subscription"
    }

    // MARK: Which torrents are ready

    /// The hashes this service can play at once. Nil if it cannot tell, as Real-Debrid no longer does for torrents
    /// outside the user's own list.
    func ready(_ hashes: [String]) async -> (have: Set<String>, isComplete: Bool) {
        if service == .realDebrid {
            let list = try? await call("GET", "/torrents", [("limit", "100")], timeout: 10) as? [JSON]
            let have = (list ?? []).filter { $0["status"] as? String == "downloaded" }.compactMap { ($0["hash"] as? String)?.lowercased() }
            return (Set(have).intersection(hashes), false)
        }
        let size = service == .torBox ? 25 : service == .debridLink ? 20 : 100
        let parts = stride(from: 0, to: hashes.count, by: size).map { Array(hashes[$0..<min($0 + size, hashes.count)]) }
        return await withTaskGroup(of: Set<String>?.self) { group in
            for p in parts { group.addTask { try? await check(p) } }
            var have: Set<String> = [], complete = true
            for await r in group { if let r { have.formUnion(r) } else { complete = false } }
            return (have, complete)
        }
    }
    private func check(_ hashes: [String]) async throws -> Set<String> {
        switch service {
        case .realDebrid: return []
        case .torBox:
            let any = try await call("GET", "/torrents/checkcached", hashes.map { ("hash", $0) } + [("format", "object"), ("list_files", "false")], timeout: 10)
            if let list = any as? [JSON] { return Set(list.compactMap { ($0["hash"] as? String)?.lowercased() }) }
            return Set((any as? JSON ?? [:]).filter { !($0.value is NSNull) && $0.value as? Bool != false }.keys.map { $0.lowercased() })
        case .allDebrid:
            let o = try await call("POST", "/magnet/instant", hashes.map { ("magnets[]", $0) }, timeout: 10) as? JSON
            guard let list = o?["magnets"] as? [JSON] else { throw URLError(.cannotParseResponse) }
            return Set(list.filter { $0["instant"] as? Bool == true }.compactMap { ($0["hash"] as? String)?.lowercased() })
        case .premiumize:
            let o = try await call("GET", "/cache/check", hashes.map { ("items[]", $0) }, timeout: 10) as? JSON
            guard let list = o?["response"] as? [Any] else { throw URLError(.cannotParseResponse) }
            return Set(zip(hashes, list).filter { $0.1 as? Bool == true }.map(\.0))
        case .debridLink:
            let o = try await call("GET", "/seedbox/cached", [("url", hashes.joined(separator: ","))], timeout: 10) as? JSON ?? [:]
            return Set(o.filter { $0.value is JSON }.keys.map { $0.lowercased() })
        }
    }

    // MARK: The link of one file

    func link(_ hash: String, _ want: Want) async throws -> URL {
        let magnet = "magnet:?xt=urn:btih:\(hash)"
        let found: String? = switch service {
        case .realDebrid: try await realDebrid(magnet, want)
        case .torBox: try await torBox(magnet, want)
        case .allDebrid: try await allDebrid(magnet, want)
        case .premiumize: try await premiumize(magnet, want)
        case .debridLink: try await debridLink(magnet, want)
        }
        guard let u = found.flatMap(URL.init(string:)) else { throw Failure(message: "\(service.title) gave no link for this source.") }
        return u
    }
    private var notReady: Failure { Failure(message: "\(service.title) does not have this source ready. Choose another one.") }
    private func chosen(_ files: [File], _ want: Want, ordered: Bool) throws -> File {
        guard let f = Self.pick(files, want, ordered: ordered) else { throw Failure(message: "This source does not contain the video you chose.") }
        return f
    }
    private static func text(_ v: Any?) -> String? { (v as? String) ?? (v as? NSNumber)?.stringValue }
    private static func size(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? (v as? String).flatMap { Int64($0) } ?? 0 }

    private func realDebrid(_ magnet: String, _ want: Want) async throws -> String? {
        guard let id = Self.text((try await call("POST", "/torrents/addMagnet", [("magnet", magnet)]) as? JSON)?["id"]) else { throw notReady }
        do {
            var file: File?
            for _ in 0..<16 {
                let o = try await call("GET", "/torrents/info/\(id)") as? JSON ?? [:]
                let rows = o["files"] as? [JSON] ?? []
                switch o["status"] as? String {
                case "waiting_files_selection" where file == nil:
                    let f = try chosen(rows.map { File(name: $0["path"] as? String ?? "", size: Self.size($0["bytes"]), ref: Self.text($0["id"]) ?? "") }, want, ordered: true)
                    _ = try await call("POST", "/torrents/selectFiles/\(id)", [("files", f.ref)])
                    file = f
                    continue
                case "downloaded":
                    // One link for each selected file, in order.
                    let links = o["links"] as? [String] ?? []
                    let at = rows.filter { Self.size($0["selected"]) == 1 }.firstIndex { Self.text($0["id"]) == file?.ref } ?? 0
                    guard links.indices.contains(at) else { throw notReady }
                    return (try await call("POST", "/unrestrict/link", [("link", links[at])]) as? JSON)?["download"] as? String
                case "queued", "downloading", "error", "virus", "dead", "magnet_error": throw notReady
                default: break
                }
                try await Task.sleep(for: pause)
            }
            throw notReady
        } catch {
            // Only what was added a moment ago is taken out of the user's list again.
            let me = self
            Task { _ = try? await me.call("DELETE", "/torrents/delete/\(id)") }
            throw error
        }
    }

    private func torBox(_ magnet: String, _ want: Want) async throws -> String? {
        // The same torrent twice gives the one that is there already.
        let made = try await call("POST", "/torrents/createtorrent", [("magnet", magnet), ("allow_zip", "false"), ("as_queued", "false")]) as? JSON
        guard let id = Self.text(made?["torrent_id"]) else { throw notReady }
        for _ in 0..<8 {
            let any = try await call("GET", "/torrents/mylist", [("id", id), ("bypass_cache", "true")])
            let o = any as? JSON ?? (any as? [JSON])?.first ?? [:]
            if o["download_finished"] as? Bool == true || o["download_present"] as? Bool == true {
                let files = (o["files"] as? [JSON] ?? []).map { File(name: $0["name"] as? String ?? $0["short_name"] as? String ?? "", size: Self.size($0["size"]), ref: Self.text($0["id"]) ?? "") }
                let f = try chosen(files, want, ordered: true)
                return try await call("GET", "/torrents/requestdl", [("token", key), ("torrent_id", id), ("file_id", f.ref), ("zip_link", "false")]) as? String
            }
            try await Task.sleep(for: pause)
        }
        throw notReady
    }

    private func allDebrid(_ magnet: String, _ want: Want) async throws -> String? {
        let added = ((try await call("POST", "/magnet/upload", [("magnets[]", magnet)]) as? JSON)?["magnets"] as? [JSON])?.first
        guard let id = Self.text(added?["id"]) else { throw notReady }
        for _ in 0..<5 {
            let any = (try await call("GET", "/magnet/status", [("id", id)]) as? JSON)?["magnets"]
            let all = any as? [JSON] ?? (any as? JSON).map { $0["id"] == nil ? $0.values.compactMap { $0 as? JSON } : [$0] } ?? []
            let o = all.first { Self.text($0["id"]) == id } ?? [:]
            let code = (o["statusCode"] as? NSNumber)?.intValue ?? 0
            if code > 4 { throw notReady }
            if code == 4 {
                var files = (o["links"] as? [JSON] ?? []).map { File(name: $0["filename"] as? String ?? "", size: Self.size($0["size"]), ref: $0["link"] as? String ?? "") }
                if files.isEmpty {
                    let tree = ((try await call("POST", "/magnet/files", [("id[]", id)]) as? JSON)?["magnets"] as? [JSON])?.first
                    files = Self.flat(tree?["files"] as? [JSON] ?? [])
                }
                let o = try await call("GET", "/link/unlock", [("link", try chosen(files, want, ordered: false).ref)]) as? JSON
                return o?["link"] as? String
            }
            try await Task.sleep(for: pause * 2)
        }
        throw notReady
    }
    /// AllDebrid nests folders: n is a name, s a size, l a link and e the contents.
    static func flat(_ rows: [JSON]) -> [File] {
        rows.flatMap { r -> [File] in
            if let inner = r["e"] as? [JSON] { return flat(inner) }
            guard let l = r["l"] as? String else { return [] }
            return [File(name: r["n"] as? String ?? "", size: size(r["s"]), ref: l)]
        }
    }

    private func premiumize(_ magnet: String, _ want: Want) async throws -> String? {
        let rows = (try await call("POST", "/transfer/directdl", [("src", magnet)]) as? JSON)?["content"] as? [JSON] ?? []
        if rows.isEmpty { throw notReady }
        return try chosen(rows.map { File(name: $0["path"] as? String ?? "", size: Self.size($0["size"]), ref: $0["link"] as? String ?? "") }, want, ordered: false).ref
    }

    private func debridLink(_ magnet: String, _ want: Want) async throws -> String? {
        guard let id = (try await call("POST", "/seedbox/add", [("url", magnet), ("async", "true")]) as? JSON)?["id"] as? String else { throw notReady }
        for _ in 0..<10 {
            let any = try await call("GET", "/seedbox/list", [("ids", id)])
            let o = (any as? [JSON])?.first ?? any as? JSON ?? [:]
            if (o["status"] as? NSNumber)?.intValue == 6 || (o["downloadPercent"] as? NSNumber)?.doubleValue == 100 {
                let files = (o["files"] as? [JSON] ?? []).map { File(name: $0["name"] as? String ?? "", size: Self.size($0["size"]), ref: $0["downloadUrl"] as? String ?? "") }
                return try chosen(files, want, ordered: true).ref
            }
            try await Task.sleep(for: pause)
        }
        let me = self
        Task { _ = try? await me.call("DELETE", "/seedbox/\(id)/remove") }
        throw notReady
    }

    // MARK: Files

    private static let video: Set<String> = ["mkv", "mp4", "avi", "m4v", "webm", "ts", "mov", "wmv", "m2ts"]
    private static func last(_ path: String) -> String { (path.split(separator: "/").last.map(String.init) ?? path).lowercased() }
    private static func matches(_ name: String, _ pattern: String) -> Bool { name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    /// The file by its name, then by its episode, then by its place in the torrent. Of a film, the largest video.
    /// `ordered` is false for services that leave files out, which makes places meaningless.
    static func pick(_ files: [File], _ want: Want, ordered: Bool) -> File? {
        func isVideo(_ f: File) -> Bool { video.contains((f.name as NSString).pathExtension.lowercased()) }
        let clips = files.filter { isVideo($0) && !isSample(last($0.name)) }
        if let n = want.file.map(last), let f = clips.first(where: { last($0.name) == n }) { return f }
        let placed = want.index.flatMap { ordered && files.indices.contains($0) && isVideo(files[$0]) ? files[$0] : nil }
        let largest = clips.max { $0.size < $1.size }
        guard let e = want.episode else { return placed ?? largest }
        let s = want.season ?? 1
        let exact = clips.filter { matches($0.name, "(?<![a-z0-9])s0*\(s)[ ._-]*(e\\d+[ ._-]*)*e0*\(e)(?!\\d)") || matches(last($0.name), "(?<!\\d)0*\(s)x0*\(e)(?!\\d)") }
        if let f = exact.max(by: { $0.size < $1.size }) { return f }
        if let placed { return placed }
        // A pack that names its episodes and does not name this one is the wrong pack.
        return clips.count == 1 && !matches(last(clips[0].name), "s\\d+[ ._-]*e\\d+") ? clips[0] : nil
    }
    private static func isSample(_ name: String) -> Bool { matches(name, "(?<![a-z0-9])sample(?![a-z0-9])") }
}
