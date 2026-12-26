import Foundation

// Shapes from the Stremio addon protocol. Addons are third-party servers that often send a number where a
// string belongs, or one broken row in a good list, so decoding is lenient: a bad field is dropped, not fatal.

extension KeyedDecodingContainer {
    func flexString(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s.isEmpty ? nil : s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }
    func flexInt(_ key: Key) -> Int? {
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i }
        if let d = try? decodeIfPresent(Double.self, forKey: key), d.isFinite, abs(d) < 1e15 { return Int(d) }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }
    func flexBool(_ key: Key) -> Bool {
        if let b = try? decodeIfPresent(Bool.self, forKey: key) { return b }
        return flexInt(key).map { $0 != 0 } ?? false
    }
    func lossyArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T]? {
        (try? decodeIfPresent(LossyArray<T>.self, forKey: key))?.values
    }
}

struct LossyArray<T: Decodable>: Decodable {
    var values: [T] = []
    private struct Skip: Decodable {}
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let v = try? c.decode(T.self) { values.append(v) } else { _ = try? c.decode(Skip.self) }
        }
    }
}

struct Video: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var season: Int?
    var episode: Int?
    var released: Date?
    var overview: String?
    var thumbnail: String?

    enum CodingKeys: String, CodingKey {
        case id, title, name, season, episode, number, released, firstAired, overview, description, thumbnail
    }

    init(id: String, title: String, season: Int? = nil, episode: Int? = nil, released: Date? = nil) {
        self.id = id; self.title = title; self.season = season; self.episode = episode; self.released = released
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.flexString(.id) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "video without id")
        }
        self.id = id
        season = c.flexInt(.season)
        episode = c.flexInt(.episode) ?? c.flexInt(.number)
        title = c.flexString(.title) ?? c.flexString(.name) ?? episode.map { "Episode \($0)" } ?? "Video"
        released = (c.flexString(.released) ?? c.flexString(.firstAired)).flatMap(ISODate.parse)
        overview = c.flexString(.overview) ?? c.flexString(.description)
        thumbnail = c.flexString(.thumbnail)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(season, forKey: .season)
        try c.encodeIfPresent(episode, forKey: .episode)
        try c.encodeIfPresent(released.map(ISODate.string), forKey: .released)
        try c.encodeIfPresent(overview, forKey: .overview)
        try c.encodeIfPresent(thumbnail, forKey: .thumbnail)
    }

    var isOut: Bool { released.map { $0 <= Date() } ?? true }

    var code: String? {
        guard let episode else { return nil }
        return season.map { "S\($0) E\(episode)" } ?? "E\(episode)"
    }
}

struct Meta: Codable, Hashable, Identifiable {
    var id: String
    var type: String
    var name: String
    var poster: String?
    var background: String?
    var logo: String?
    var description: String?
    var releaseInfo: String?
    var imdbRating: String?
    var runtime: String?
    var genres: [String]?
    var cast: [String]?
    var videos: [Video]?
    var released: String?
    var defaultVideoId: String?

    enum CodingKeys: String, CodingKey {
        case id, type, name, poster, background, logo, description, releaseInfo, year, imdbRating, runtime
        case genres, genre, cast, videos, released, behaviorHints, imdb_id, defaultVideoId
    }
    private struct Hints: Decodable { var defaultVideoId: String? }

    init(id: String, type: String, name: String, poster: String? = nil, background: String? = nil) {
        self.id = id; self.type = type; self.name = name; self.poster = poster; self.background = background
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.flexString(.id) ?? c.flexString(.imdb_id), let name = c.flexString(.name) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "meta without id or name")
        }
        self.id = id
        self.name = name
        type = c.flexString(.type) ?? "movie"
        poster = c.flexString(.poster)
        background = c.flexString(.background)
        logo = c.flexString(.logo)
        description = c.flexString(.description)
        releaseInfo = c.flexString(.releaseInfo) ?? c.flexString(.year)
        imdbRating = c.flexString(.imdbRating)
        runtime = c.flexString(.runtime)
        genres = c.lossyArray(String.self, .genres) ?? c.lossyArray(String.self, .genre)
        cast = c.lossyArray(String.self, .cast)
        videos = c.lossyArray(Video.self, .videos)
        released = c.flexString(.released)
        defaultVideoId = c.flexString(.defaultVideoId)
            ?? (try? c.decodeIfPresent(Hints.self, forKey: .behaviorHints))?.defaultVideoId
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type, forKey: .type)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(poster, forKey: .poster)
        try c.encodeIfPresent(background, forKey: .background)
        try c.encodeIfPresent(logo, forKey: .logo)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(releaseInfo, forKey: .releaseInfo)
        try c.encodeIfPresent(imdbRating, forKey: .imdbRating)
        try c.encodeIfPresent(runtime, forKey: .runtime)
        try c.encodeIfPresent(genres, forKey: .genres)
        try c.encodeIfPresent(cast, forKey: .cast)
        try c.encodeIfPresent(videos, forKey: .videos)
        try c.encodeIfPresent(released, forKey: .released)
        try c.encodeIfPresent(defaultVideoId, forKey: .defaultVideoId)
    }

    var isSeries: Bool { type == "series" || (type == "anime" && (videos?.count ?? 2) > 1) }

    /// Aired order, specials (season 0) last.
    var orderedVideos: [Video] {
        (videos ?? []).sorted {
            let a = ($0.season ?? 1) == 0 ? Int.max : ($0.season ?? 1)
            let b = ($1.season ?? 1) == 0 ? Int.max : ($1.season ?? 1)
            return a != b ? a < b : ($0.episode ?? 0) < ($1.episode ?? 0)
        }
    }

    /// The next aired episode after `videoId`. Never rolls from a regular season into the specials.
    func nextVideo(after videoId: String) -> Video? {
        let all = orderedVideos
        guard let i = all.firstIndex(where: { $0.id == videoId }), i + 1 < all.count else { return nil }
        let next = all[i + 1]
        if next.season == 0, all[i].season != 0 { return nil }
        return next.isOut ? next : nil
    }
}

struct CatalogExtra: Codable, Hashable {
    var name: String
    var isRequired: Bool
    var options: [String]?

    enum CodingKeys: String, CodingKey { case name, isRequired, options }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        isRequired = c.flexBool(.isRequired)
        options = c.lossyArray(String.self, .options)
    }
}

struct Catalog: Codable, Hashable {
    var type: String
    var id: String
    var name: String?
    var extra: [CatalogExtra]?
    var extraSupported: [String]?

    enum CodingKeys: String, CodingKey { case type, id, name, extra, extraSupported }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        name = c.flexString(.name)
        extra = c.lossyArray(CatalogExtra.self, .extra)
        extraSupported = c.lossyArray(String.self, .extraSupported)
    }

    func supports(_ extraName: String) -> Bool {
        extra?.contains { $0.name == extraName } == true || extraSupported?.contains(extraName) == true
    }
    var requiresExtra: Bool { extra?.contains { $0.isRequired } == true }
    var genres: [String] { extra?.first { $0.name == "genre" }?.options ?? [] }
}

struct Resource: Codable, Hashable {
    var name: String
    var types: [String]?
    var idPrefixes: [String]?
    /// Written as a bare string in the manifest: the manifest's own types and prefixes apply.
    var isBare: Bool

    enum CodingKeys: String, CodingKey { case name, types, idPrefixes }
    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            name = s; isBare = true
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        types = c.lossyArray(String.self, .types)
        idPrefixes = c.lossyArray(String.self, .idPrefixes)
        isBare = false
    }
    func encode(to encoder: Encoder) throws {
        if isBare {
            var c = encoder.singleValueContainer()
            try c.encode(name)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encodeIfPresent(types, forKey: .types)
            try c.encodeIfPresent(idPrefixes, forKey: .idPrefixes)
        }
    }
}

struct Manifest: Codable, Hashable {
    struct Hints: Codable, Hashable {
        var adult: Bool
        var configurable: Bool
        var configurationRequired: Bool
        enum CodingKeys: String, CodingKey { case adult, configurable, configurationRequired }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            adult = c.flexBool(.adult)
            configurable = c.flexBool(.configurable)
            configurationRequired = c.flexBool(.configurationRequired)
        }
    }

    var id: String
    var name: String
    var version: String?
    var description: String?
    var logo: String?
    var types: [String]?
    var idPrefixes: [String]?
    var resources: [Resource]?
    var catalogs: [Catalog]?
    var behaviorHints: Hints?

    enum CodingKeys: String, CodingKey {
        case id, name, version, description, logo, types, idPrefixes, resources, catalogs, behaviorHints
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.flexString(.name) ?? id
        version = c.flexString(.version)
        description = c.flexString(.description)
        logo = c.flexString(.logo)
        types = c.lossyArray(String.self, .types)
        idPrefixes = c.lossyArray(String.self, .idPrefixes)
        resources = c.lossyArray(Resource.self, .resources)
        catalogs = c.lossyArray(Catalog.self, .catalogs)
        behaviorHints = try? c.decodeIfPresent(Hints.self, forKey: .behaviorHints)
    }
}

struct Addon: Codable, Hashable, Identifiable {
    var transportUrl: String
    var manifest: Manifest
    var enabled: Bool = true
    var id: String { transportUrl }

    enum CodingKeys: String, CodingKey { case transportUrl, manifest, enabled }
    init(transportUrl: String, manifest: Manifest, enabled: Bool = true) {
        self.transportUrl = transportUrl; self.manifest = manifest; self.enabled = enabled
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transportUrl = try c.decode(String.self, forKey: .transportUrl)
        manifest = try c.decode(Manifest.self, forKey: .manifest)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }

    /// Mirrors `addonAccepts` in src/lib/addons.ts.
    func accepts(_ resource: String, type: String, id: String) -> Bool {
        let all = manifest.resources ?? []
        let specific = all.filter { $0.name == resource && !$0.isBare }
        func prefixOK(_ prefixes: [String]?) -> Bool {
            guard let prefixes, !prefixes.isEmpty else { return true }
            return prefixes.contains { id.hasPrefix($0) }
        }
        if !specific.isEmpty {
            return specific.contains {
                ($0.types ?? manifest.types ?? []).contains(type) && prefixOK($0.idPrefixes ?? manifest.idPrefixes)
            }
        }
        guard all.contains(where: { $0.name == resource }) else { return false }
        return manifest.types?.contains(type) == true && prefixOK(manifest.idPrefixes)
    }

    func offers(_ resource: String) -> Bool { manifest.resources?.contains { $0.name == resource } == true }
}

struct SubtitleFile: Codable, Hashable, Identifiable {
    var id: String
    var url: String
    var lang: String
    enum CodingKeys: String, CodingKey { case id, url, lang }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        id = c.flexString(.id) ?? url
        lang = c.flexString(.lang) ?? "und"
    }
}

struct StreamItem: Decodable, Hashable {
    var name: String?
    var title: String?
    var url: String?
    var infoHash: String?
    var fileIdx: Int?
    var ytId: String?
    var externalUrl: String?
    var subtitles: [SubtitleFile]
    var sources: [String]
    var bingeGroup: String?
    var filename: String?
    var videoSize: Int?
    var headers: [String: String]
    var addonName = ""
    var addonIndex = 0

    enum CodingKeys: String, CodingKey {
        case name, title, description, url, infoHash, fileIdx, ytId, externalUrl, subtitles, sources, behaviorHints
    }
    private struct Hints: Decodable {
        struct Proxy: Decodable { var request: [String: String]? }
        var bingeGroup: String?
        var filename: String?
        var videoSize: Int?
        var headers: [String: String]?
        enum CodingKeys: String, CodingKey { case bingeGroup, filename, videoSize, proxyHeaders }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bingeGroup = c.flexString(.bingeGroup)
            filename = c.flexString(.filename)
            videoSize = c.flexInt(.videoSize)
            headers = (try? c.decodeIfPresent(Proxy.self, forKey: .proxyHeaders))?.request
        }
    }

    init(name: String? = nil, title: String? = nil, url: String? = nil, infoHash: String? = nil) {
        self.name = name; self.title = title; self.url = url; self.infoHash = infoHash
        subtitles = []; sources = []; headers = [:]
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.flexString(.name)
        title = c.flexString(.title) ?? c.flexString(.description)
        url = c.flexString(.url)
        infoHash = c.flexString(.infoHash)?.lowercased()
        fileIdx = c.flexInt(.fileIdx)
        ytId = c.flexString(.ytId)
        externalUrl = c.flexString(.externalUrl)
        subtitles = c.lossyArray(SubtitleFile.self, .subtitles) ?? []
        sources = c.lossyArray(String.self, .sources) ?? []
        let hints = try? c.decodeIfPresent(Hints.self, forKey: .behaviorHints)
        bingeGroup = hints?.bingeGroup
        filename = hints?.filename
        videoSize = hints?.videoSize
        headers = hints?.headers ?? [:]
    }
}

enum ISODate {
    // ISO8601DateFormatter is documented thread-safe.
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()
    nonisolated(unsafe) private static let day: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]; return f
    }()
    static func parse(_ s: String) -> Date? {
        fractional.date(from: s) ?? plain.date(from: s) ?? (s.count >= 10 ? day.date(from: String(s.prefix(10))) : nil)
    }
    static func string(_ d: Date) -> String { fractional.string(from: d) }
}
