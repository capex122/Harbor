import Foundation

/// Requests to Stremio addons. No state: which addons are installed lives in `AddonStore`.
enum AddonClient {
    static let cinemeta = "https://v3-cinemeta.strem.io/manifest.json"
    static let kitsu = "https://anime-kitsu.strem.fun/manifest.json"
    static let openSubtitles = "https://opensubtitles-v3.strem.io/manifest.json"

    /// `path` is already percent-encoded. A query on the transport URL stays a query (src/lib/addon-url.ts).
    static func url(_ transport: String, _ path: String) -> URL? {
        guard var c = URLComponents(string: transport) else { return nil }
        var base = c.percentEncodedPath
        if let r = base.range(of: #"/manifest\.json/?$"#, options: [.regularExpression, .caseInsensitive]) {
            base.removeSubrange(r)
        }
        while base.hasSuffix("/") { base.removeLast() }
        c.percentEncodedPath = base + "/" + path
        c.fragment = nil
        return c.url
    }

    /// Accepts stremio:// links, bare hosts and links with or without /manifest.json.
    static func normalize(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["stremio://", "harbor://"] where s.lowercased().hasPrefix(scheme) {
            s = "https://" + s.dropFirst(scheme.count)
        }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return nil }
        if c.percentEncodedPath.lowercased().hasSuffix("manifest.json") { return s }
        return url(s, "manifest.json")?.absoluteString
    }

    static func manifest(_ transport: String) async throws -> Manifest {
        guard let u = URL(string: transport) else { throw URLError(.badURL) }
        return try await HTTP.json(Manifest.self, u)
    }

    private struct Metas: Decodable {
        var values: [Meta]
        enum CodingKeys: String, CodingKey { case metas, metasDetailed }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            values = c.lossyArray(Meta.self, .metas) ?? c.lossyArray(Meta.self, .metasDetailed) ?? []
        }
    }
    private struct OneMeta: Decodable { var meta: Meta }
    private struct Streams: Decodable {
        var values: [StreamItem]
        enum CodingKeys: String, CodingKey { case streams }
        init(from decoder: Decoder) throws {
            values = try decoder.container(keyedBy: CodingKeys.self).lossyArray(StreamItem.self, .streams) ?? []
        }
    }
    private struct Subs: Decodable {
        var values: [SubtitleFile]
        enum CodingKeys: String, CodingKey { case subtitles }
        init(from decoder: Decoder) throws {
            values = try decoder.container(keyedBy: CodingKeys.self).lossyArray(SubtitleFile.self, .subtitles) ?? []
        }
    }
    private struct Community: Decodable {
        var values: [Addon]
        enum CodingKeys: String, CodingKey { case addons }
        init(from decoder: Decoder) throws {
            values = try decoder.container(keyedBy: CodingKeys.self).lossyArray(Addon.self, .addons) ?? []
        }
    }

    static func catalog(_ transport: String, type: String, id: String, extras: [(String, String)] = [],
                        maxAge: TimeInterval = 3 * 3600) async throws -> [Meta] {
        var path = "catalog/\(HTTP.encode(type))/\(HTTP.encode(id))"
        if !extras.isEmpty { path += "/" + extras.map { "\(HTTP.encode($0.0))=\(HTTP.encode($0.1))" }.joined(separator: "&") }
        guard let u = url(transport, path + ".json") else { throw URLError(.badURL) }
        let metas = try await HTTP.json(Metas.self, u, maxAge: maxAge).values
        var seen = Set<String>()
        return metas.filter { seen.insert($0.id).inserted }
    }

    static func meta(_ addons: [Addon], type: String, id: String) async -> Meta? {
        for a in addons where a.accepts("meta", type: type, id: id) {
            guard let u = url(a.transportUrl, "meta/\(HTTP.encode(type))/\(HTTP.encode(id)).json") else { continue }
            if let m = try? await HTTP.json(OneMeta.self, u, maxAge: 12 * 3600).meta { return m }
        }
        return nil
    }

    struct StreamBatch { var addon: String; var items: [StreamItem]; var didAnswer = true }
    /// Lets a test or a demo screen answer without add-ons.
    nonisolated(unsafe) static var stub: [StreamBatch]?
    /// AIOStreams asks many other add-ons before it answers (addonTimeoutFor in src/lib/streams/addons.ts).
    static func patience(_ a: Addon) -> TimeInterval {
        "\(a.manifest.id) \(a.manifest.name) \(a.transportUrl)".range(of: "aio[ -]?streams", options: [.regularExpression, .caseInsensitive]) == nil ? 25 : 60
    }
    /// Some add-on servers turn away what does not look like a browser; the desktop sends this too.
    private static let browser = ["Accept": "application/json, text/plain, */*",
                                  "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"]

    /// One batch per addon as it answers, so a slow addon never holds back a fast one.
    static func streams(_ addons: [Addon], type: String, id: String) -> AsyncStream<StreamBatch> {
        if let stub { return AsyncStream { out in stub.forEach { out.yield($0) }; out.finish() } }
        let targets = addons.enumerated().filter { $0.element.accepts("stream", type: type, id: id) }
        return AsyncStream { out in
            let task = Task {
                await withTaskGroup(of: StreamBatch.self) { group in
                    for (index, addon) in targets {
                        group.addTask {
                            guard let u = url(addon.transportUrl, "stream/\(HTTP.encode(type))/\(HTTP.encode(id)).json"),
                                  var list = try? await HTTP.json(Streams.self, u, headers: browser, timeout: patience(addon)).values else {
                                return StreamBatch(addon: addon.manifest.name, items: [], didAnswer: false)
                            }
                            for i in list.indices {
                                list[i].addonName = addon.manifest.name
                                list[i].addonIndex = index
                            }
                            return StreamBatch(addon: addon.manifest.name, items: list)
                        }
                    }
                    for await batch in group { out.yield(batch) }
                }
                out.finish()
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    static func subtitles(_ addons: [Addon], type: String, id: String) async -> [SubtitleFile] {
        await withTaskGroup(of: [SubtitleFile].self) { group in
            for a in addons where a.accepts("subtitles", type: type, id: id) {
                group.addTask {
                    guard let u = url(a.transportUrl, "subtitles/\(HTTP.encode(type))/\(HTTP.encode(id)).json") else { return [] }
                    return (try? await HTTP.json(Subs.self, u, maxAge: 3600, timeout: 12).values) ?? []
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    static func community() async throws -> [Addon] {
        guard let u = url(cinemeta, "addon_catalog/all/community.json") else { throw URLError(.badURL) }
        return try await HTTP.json(Community.self, u, maxAge: 86_400).values
            .filter { $0.manifest.behaviorHints?.adult != true }
    }
}
