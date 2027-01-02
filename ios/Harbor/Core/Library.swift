import Foundation
import Observation

struct Progress: Codable, Hashable {
    var position: Double
    var duration: Double
    var at: Date
    var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    /// Harbor's CW_FINISHED_RATIO.
    var isFinished: Bool { fraction >= 0.9 }
}

struct LibraryEntry: Codable, Hashable, Identifiable {
    var id: String
    var type: String
    var name: String
    var poster: String?
    var background: String?
    var saved = false
    var modified = Date()
    var lastWatched: Date?
    /// The video to continue with: for a series, the episode.
    var videoId: String?
    var season: Int?
    var episode: Int?
    /// Keyed by video id.
    var progress: [String: Progress] = [:]
    var watched: Set<String> = []

    var meta: Meta { Meta(id: id, type: type, name: name, poster: poster, background: background) }
    var current: Progress? { videoId.flatMap { progress[$0] } }
    var episodeLabel: String? {
        guard let episode, episode > 0 else { return nil }
        return season.map { "S\($0) E\(episode)" } ?? "E\(episode)"
    }

    /// In the middle of something, or a next episode is waiting.
    var belongsInContinue: Bool {
        guard lastWatched != nil, let videoId, !watched.contains(videoId) else { return false }
        guard let p = progress[videoId] else { return type != "movie" }
        return !p.isFinished && (p.position > 30 || type != "movie")
    }
}

@MainActor @Observable
final class Library {
    static let shared = Library()
    private(set) var entries: [String: LibraryEntry] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let file: String

    init(file: String = "library.json") {
        self.file = file
        entries = Files.load([String: LibraryEntry].self, file) ?? [:]
    }

    var continueWatching: [LibraryEntry] {
        entries.values.filter(\.belongsInContinue)
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
    }
    var saved: [LibraryEntry] { entries.values.filter(\.saved).sorted { $0.modified > $1.modified } }
    var history: [LibraryEntry] {
        entries.values.filter { $0.lastWatched != nil }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
    }

    func isSaved(_ id: String) -> Bool { entries[id]?.saved == true }

    func toggleSaved(_ meta: Meta) {
        var e = entry(meta)
        e.saved.toggle()
        put(e)
        StremioAccount.shared.push(e)
        HarborSync.shared.saved(e)
    }

    private func entry(_ m: Meta) -> LibraryEntry {
        var e = entries[m.id] ?? LibraryEntry(id: m.id, type: m.type, name: m.name)
        e.poster = m.poster ?? e.poster
        e.background = m.background ?? e.background
        return e
    }

    func resumePosition(_ id: String, videoId: String) -> Double? {
        guard let p = entries[id]?.progress[videoId], !p.isFinished, p.position > 10 else { return nil }
        return p.position
    }

    /// Called every few seconds of playback; `final` marks the moments worth a network write.
    func record(_ meta: Meta, video: Video, position: Double, duration: Double, final: Bool) {
        guard duration > 60, position >= 0, position.isFinite else { return }
        var e = entry(meta)
        let p = Progress(position: position, duration: duration, at: Date())
        e.progress[video.id] = p
        e.lastWatched = Date()
        e.videoId = video.id
        e.season = video.season
        e.episode = video.episode
        if p.isFinished {
            e.watched.insert(video.id)
            if let next = meta.nextVideo(after: video.id) {
                e.videoId = next.id
                e.season = next.season
                e.episode = next.episode
            }
        } else {
            e.watched.remove(video.id)
        }
        put(e)
        if final {
            StremioAccount.shared.push(e, played: video, progress: p)
            HarborSync.shared.played(e, video, p)
        }
    }

    func setWatched(_ meta: Meta, _ video: Video, _ on: Bool) {
        var e = entry(meta)
        if on { e.watched.insert(video.id) } else { e.watched.remove(video.id); e.progress[video.id] = nil }
        put(e)
        HarborSync.shared.watched(e, video, on)
    }

    func removeFromContinue(_ id: String) {
        guard var e = entries[id] else { return }
        e.lastWatched = nil
        put(e)
        HarborSync.shared.stillWatching(e)
    }

    /// Takes over what the account knows when it is newer than what this phone knows.
    func adopt(_ remote: [LibraryEntry]) {
        for r in remote {
            guard var mine = entries[r.id] else { entries[r.id] = r; continue }
            guard r.modified > mine.modified else { continue }
            mine.saved = r.saved
            mine.poster = r.poster ?? mine.poster
            mine.background = r.background ?? mine.background
            mine.lastWatched = r.lastWatched ?? mine.lastWatched
            if let v = r.videoId { mine.videoId = v; mine.season = r.season; mine.episode = r.episode }
            mine.progress.merge(r.progress) { $0.at > $1.at ? $0 : $1 }
            mine.watched.formUnion(r.watched)
            mine.modified = r.modified
            entries[r.id] = mine
        }
        scheduleSave()
    }

    /// Takes over the watch state of the Harbor account. `except` names records changed here and not yet sent.
    func adopt(_ d: WatchDoc, except: Set<String> = []) {
        func update(_ id: String, _ base: LibraryEntry? = nil, _ change: (inout LibraryEntry) -> Void) {
            guard var e = entries[id] ?? base else { return }
            e.poster = e.poster ?? base?.poster
            e.background = e.background ?? base?.background
            change(&e)
            entries[id] = e
        }
        for r in d.saved where !except.contains("list/" + r.id) {
            update(r.id, r) { e in if !e.saved { e.saved = true; e.modified = max(e.modified, r.modified) } }
        }
        for id in d.unsaved where !except.contains("list/" + id) { update(id) { $0.saved = false } }
        for r in d.watching where !except.contains("watching/" + r.id) {
            update(r.id, r) { e in
                e.progress.merge(r.progress) { $0.at > $1.at ? $0 : $1 }
                guard let t = r.lastWatched, t >= e.lastWatched ?? .distantPast else { return }
                e.lastWatched = t
                e.videoId = r.videoId
                e.season = r.season
                e.episode = r.episode
                if let v = r.videoId { e.watched.remove(v) }
            }
        }
        for id in d.stopped where !except.contains("watching/" + id) { update(id) { $0.lastWatched = nil } }
        for p in d.places {
            update(p.id) { e in
                let v = WatchDoc.videoId(p.id, p.season, p.episode)
                if p.progress.at > e.progress[v]?.at ?? .distantPast { e.progress[v] = p.progress }
            }
        }
        for m in d.marks where !except.contains("overrides/\(m.id)|\(m.season ?? 0)|\(m.episode ?? 0)") && !except.contains("movies/" + m.id) {
            update(m.id) { e in
                let v = WatchDoc.videoId(m.id, m.season, m.episode)
                if m.on { e.watched.insert(v) } else { e.watched.remove(v) }
            }
        }
        scheduleSave()
    }

    private func put(_ e: LibraryEntry) {
        var e = e
        e.modified = Date()
        entries[e.id] = e
        scheduleSave()
    }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.flush()
        }
    }

    /// Takes out titles that came from the account of somebody else.
    func forget(_ ids: Set<String>) {
        for id in ids { entries[id] = nil }
        scheduleSave()
    }
    func ids(of profile: String, active: String?) -> Set<String> {
        Set(profile == active ? entries.keys : (Files.load([String: LibraryEntry].self, profile + "-" + file) ?? [:]).keys)
    }

    /// Puts the data of one profile away and brings back that of another.
    func swap(from old: String, to new: String) {
        flush()
        Files.save(entries, old + "-" + file)
        entries = Files.load([String: LibraryEntry].self, new + "-" + file) ?? [:]
        flush()
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        Files.save(entries, file)
    }
}
