import Foundation
import Observation

/// Asks every enabled addon for sources of one video and keeps the ranked list current as answers arrive.
@MainActor @Observable
final class SourceFinder {
    private(set) var ranked: [RankedStream] = []
    private(set) var isSearching = false
    private(set) var hasSearched = false
    /// Sources that only exist as torrents, when no streaming server is set.
    private(set) var torrentOnly = 0

    static func streamType(_ meta: Meta) -> String {
        // Kitsu calls its titles "anime", but sources are registered as series or movie.
        meta.type == "anime" ? (meta.isSeries ? "series" : "movie") : meta.type
    }

    func search(_ meta: Meta, videoId: String, bingeGroup: String? = nil) async {
        isSearching = true
        ranked = []
        torrentOnly = 0
        var all: [StreamItem] = []
        let ranker = Self.ranker(bingeGroup)
        for await batch in AddonClient.streams(AddonStore.shared.enabled, type: Self.streamType(meta), id: videoId) {
            all += batch
            let list = ranker.rank(all)
            ranked = ranker.canPlayTorrents ? list : list.filter { $0.item.url != nil || $0.item.infoHash == nil }
            torrentOnly = list.count - ranked.count
        }
        guard !Task.isCancelled else { return }
        isSearching = false
        hasSearched = true
    }

    static func ranker(_ bingeGroup: String?) -> StreamRanker {
        StreamRanker(quality: AppSettings.shared.effectiveQuality, preferredBingeGroup: bingeGroup,
                     canPlayTorrents: !AppSettings.shared.streamingServer.isEmpty)
    }

    /// The playable sources for a video, best first. Used for the next episode.
    static func playable(_ meta: Meta, videoId: String, bingeGroup: String?) async -> [RankedStream] {
        let finder = SourceFinder()
        let search = Task { await finder.search(meta, videoId: videoId, bingeGroup: bingeGroup) }
        // One slow addon must not hold up the next episode: settle once there is something good and 6 s have gone.
        for tick in 0..<60 {
            try? await Task.sleep(for: .milliseconds(500))
            if finder.hasSearched || (tick >= 12 && finder.ranked.contains { playURL($0.item) != nil }) { break }
        }
        search.cancel()
        return finder.ranked.filter { playURL($0.item) != nil }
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
