import Foundation

struct SkipSegment: Hashable, Sendable {
    enum Kind: Sendable { case intro, recap, credits }
    var kind: Kind
    var start: Double
    var end: Double
    var label: String {
        switch kind { case .intro: "Skip intro"; case .recap: "Skip recap"; case .credits: "Skip credits" }
    }
}

/// Intro and credits times: TheIntroDB for IMDb titles, AniSkip for anime (src/lib/skip-intro).
enum SkipTimes {
    private struct Span: Decodable { var start_ms: Double?; var end_ms: Double? }
    private struct IntroDB: Decodable { var intro: [Span]?; var recap: [Span]?; var credits: [Span]? }
    private struct AniSkip: Decodable {
        struct Row: Decodable {
            struct Interval: Decodable { var startTime: Double; var endTime: Double }
            var interval: Interval
            var skipType: String
        }
        var results: [Row]?
    }
    private struct Mappings: Decodable {
        struct Row: Decodable {
            struct Attributes: Decodable { var externalSite: String?; var externalId: String? }
            var attributes: Attributes
        }
        var data: [Row]
    }

    static func fetch(metaId: String, video: Video, duration: Double) async -> [SkipSegment] {
        guard duration > 60 else { return [] }
        if metaId.hasPrefix("tt") { return await introDB(metaId, video, duration) }
        if metaId.hasPrefix("kitsu:") { return await aniSkip(metaId, video, duration) }
        return []
    }

    private static func introDB(_ id: String, _ v: Video, _ duration: Double) async -> [SkipSegment] {
        var q = "imdb_id=\(id)"
        if let s = v.season, let e = v.episode { q += "&season=\(s)&episode=\(e)" }
        q += "&duration_ms=\(Int(duration * 1000))"
        guard let u = URL(string: "https://api.theintrodb.org/v4/media?\(q)"),
              let r = try? await HTTP.json(IntroDB.self, u, maxAge: 7 * 86_400, timeout: 10) else { return [] }
        func map(_ spans: [Span]?, _ kind: SkipSegment.Kind) -> [SkipSegment] {
            (spans ?? []).compactMap {
                let start = ($0.start_ms ?? 0) / 1000, end = $0.end_ms.map { $0 / 1000 } ?? duration
                return end > start ? SkipSegment(kind: kind, start: start, end: end) : nil
            }
        }
        return (map(r.intro, .intro) + map(r.recap, .recap) + map(r.credits, .credits)).sorted { $0.start < $1.start }
    }

    private static func aniSkip(_ id: String, _ v: Video, _ duration: Double) async -> [SkipSegment] {
        guard let kitsu = Int(id.dropFirst(6)), let episode = v.episode,
              let mu = URL(string: "https://kitsu.io/api/edge/anime/\(kitsu)/mappings"),
              let map = try? await HTTP.json(Mappings.self, mu, maxAge: 30 * 86_400, timeout: 10),
              let mal = map.data.first(where: { $0.attributes.externalSite == "myanimelist/anime" })?.attributes.externalId,
              let u = URL(string: "https://api.aniskip.com/v2/skip-times/\(mal)/\(episode)?types=op&types=ed&types=mixed-op&types=mixed-ed&types=recap&episodeLength=\(Int(duration))"),
              let r = try? await HTTP.json(AniSkip.self, u, maxAge: 7 * 86_400, timeout: 10) else { return [] }
        return (r.results ?? []).map {
            let kind: SkipSegment.Kind = $0.skipType.hasSuffix("ed") ? .credits : $0.skipType == "recap" ? .recap : .intro
            return SkipSegment(kind: kind, start: $0.interval.startTime, end: $0.interval.endTime)
        }
        .sorted { $0.start < $1.start }
    }
}
