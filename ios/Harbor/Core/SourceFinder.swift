import Foundation
import Observation

/// Asks every enabled addon for sources of one video and keeps the ranked list current as answers arrive.
@MainActor @Observable
final class SourceFinder {
    private(set) var ranked: [RankedStream] = []
    /// What add-ons send in the place of sources: errors, hints and ratings. Never played by itself.
    private(set) var notices: [RankedStream] = []
    /// Add-ons that could not be reached or took too long.
    private(set) var silent: [String] = []
    private(set) var isSearching = false
    private(set) var hasSearched = false
    /// Sources that only exist as torrents, when nothing is set up that can play them, and how many are 4K or 1080p.
    private(set) var torrentOnly = 0
    private(set) var torrentOnlySharp = 0

    static func streamType(_ meta: Meta) -> String {
        // Kitsu calls its titles "anime", but sources are registered as series or movie.
        meta.type == "anime" ? (meta.isSeries ? "series" : "movie") : meta.type
    }

    func search(_ meta: Meta, videoId: String, bingeGroup: String? = nil) async {
        isSearching = true
        ranked = []
        notices = []
        silent = []
        torrentOnly = 0
        torrentOnlySharp = 0
        var all: [StreamItem] = [], asked: Set<String> = []
        let services = Debrid.mine
        var ranker = Self.ranker(bingeGroup, services)
        for await batch in AddonClient.streams(AddonStore.shared.enabled, type: Self.streamType(meta), id: videoId) {
            if !batch.didAnswer { silent.append(batch.addon) }
            all += batch.items
            show(ranker.rank(all), ranker.canPlayTorrents)
            let new = Set(batch.items.filter { $0.url == nil }.compactMap(\.infoHash)).subtracting(asked)
            guard !new.isEmpty, !services.isEmpty else { continue }
            asked.formUnion(new)
            await Self.check(Array(new), services, &ranker)
            guard !Task.isCancelled else { return }
            show(ranker.rank(all), true)
        }
        guard !Task.isCancelled else { return }
        isSearching = false
        hasSearched = true
    }

    private func show(_ list: [RankedStream], _ torrents: Bool) {
        notices = list.filter(\.info.isNotice)
        let sources = list.filter { !$0.info.isNotice }
        ranked = torrents ? sources : sources.filter { $0.item.url != nil || $0.item.infoHash == nil }
        let hidden = torrents ? [] : sources.filter { $0.item.url == nil && $0.item.infoHash != nil }
        torrentOnly = hidden.count
        torrentOnlySharp = hidden.filter { $0.info.resolution >= .p1080 }.count
    }

    private static func check(_ hashes: [String], _ services: [Debrid], _ ranker: inout StreamRanker) async {
        let answers = await withTaskGroup(of: (Int, Set<String>, Bool).self, returning: [(Int, Set<String>, Bool)].self) { group in
            for (i, s) in services.enumerated() { group.addTask { let r = await s.ready(hashes); return (i, r.have, r.isComplete) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        for (i, have, _) in answers.sorted(by: { $0.0 > $1.0 }) { for h in have { ranker.ready[h] = services[i].service } }
        if answers.allSatisfy(\.2) { ranker.missing.formUnion(hashes.filter { ranker.ready[$0] == nil }) }
    }

    static func ranker(_ bingeGroup: String?, _ services: [Debrid] = []) -> StreamRanker {
        StreamRanker(quality: AppSettings.shared.effectiveQuality, preferredBingeGroup: bingeGroup,
                     canPlayTorrents: !services.isEmpty || !AppSettings.shared.streamingServer.isEmpty)
    }

    /// The playable sources for a video, best first. Used for the next episode.
    static func playable(_ meta: Meta, videoId: String, bingeGroup: String?) async -> [RankedStream] {
        let finder = SourceFinder()
        let search = Task { await finder.search(meta, videoId: videoId, bingeGroup: bingeGroup) }
        // One slow addon must not hold up the next episode: settle once there is something good and 6 s have gone.
        for tick in 0..<60 {
            try? await Task.sleep(for: .milliseconds(500))
            if finder.hasSearched || (tick >= 12 && finder.ranked.contains { isPlayable($0.item) }) { break }
        }
        search.cancel()
        return finder.ranked.filter { isPlayable($0.item) }
    }

    static func isPlayable(_ s: StreamItem) -> Bool { playURL(s) != nil || (s.infoHash != nil && !Debrid.mine.isEmpty) }

    /// Gives a torrent the direct link of the user's debrid service. Everything else is returned as it is.
    static func open(_ s: RankedStream, _ video: Video, _ services: [Debrid] = Debrid.mine) async throws -> RankedStream {
        guard s.item.url == nil, let hash = s.item.infoHash else { return s }
        let order = services.filter { $0.service == s.readyAt } + services.filter { $0.service != s.readyAt }
        let want = Debrid.Want(file: s.item.filename, index: s.item.fileIdx, season: video.season, episode: video.episode)
        var problem: Error?
        for d in order {
            do {
                var r = s
                r.item.url = try await d.link(hash, want).absoluteString
                r.item.headers = [:]
                return r
            } catch {
                try Task.checkCancellation()
                problem = problem ?? error
            }
        }
        // The user's streaming server can still play it.
        if playURL(s.item) != nil { return s }
        throw problem ?? Debrid.Failure(message: "This source needs a debrid account or a streaming server.")
    }

    /// Direct link, or the user's own Stremio-compatible streaming server for a torrent (buildTorrentStreamUrl).
    static func playURL(_ s: StreamItem) -> URL? {
        if let u = s.url { return URL(string: u) }
        let server = AppSettings.shared.streamingServer.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let hash = s.infoHash, !server.isEmpty else { return nil }
        let trackers = s.sources.compactMap { src -> String? in
            if src.hasPrefix("tracker:") { return String(src.dropFirst(8)) }
            return src.range(of: #"^(udp|https?|wss?)://"#, options: .regularExpression) != nil ? src : nil
        }
        let query = trackers.map { "tr=\(HTTP.encode($0))" }.joined(separator: "&")
        return URL(string: "\(server)/\(hash)/\(s.fileIdx ?? -1)" + (query.isEmpty ? "" : "?\(query)"))
    }
}
