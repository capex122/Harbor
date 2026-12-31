import AVFoundation
import CryptoKit
import MediaPlayer
import Observation
import UIKit

struct Track: Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String?
    var artwork: URL?
    /// Nil for a song of the user's library, which is found when its turn comes.
    var url: URL?
    var duration: Double?
    var isPreview = false
    /// The desktop's name for where it comes from.
    var connector: String?
    var sourceId: String?
}

/// A song as the account keeps it (MusicTrack in src/lib/music/types.ts), without an address that expires or holds a password.
struct Song: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var connectorId: String?
    var sourceId: String?
    var title: String
    var artist: String
    var album: String?
    var artwork: String?
    var durationSeconds: Double?
    var durationLabel: String?
    var explicit: Bool?
    var mediaKind: String?

    init(_ t: Track) {
        id = t.id
        connectorId = t.connector ?? (t.id.hasPrefix("deezer:") ? "catalog" : nil)
        sourceId = t.sourceId ?? (t.id.hasPrefix("deezer:track:") ? String(t.id.dropFirst(13)) : nil)
        (title, artist, album) = (t.title, t.artist, t.album)
        // The address of a server's picture holds the login; it is made again from the id.
        artwork = t.id.hasPrefix("sub:") ? nil : t.artwork?.absoluteString
        // A preview's length is not the song's.
        durationSeconds = t.isPreview ? 0 : (t.duration ?? 0).rounded()
    }
    var track: Track {
        Track(id: id, title: title, artist: artist, album: album,
              artwork: id.hasPrefix("sub:") ? Subsonic.saved?.cover(String(id.dropFirst(4))) : artwork.flatMap(URL.init(string:)), url: nil,
              duration: durationSeconds.flatMap { $0 > 0 ? $0 : nil }, connector: connectorId, sourceId: sourceId)
    }
    /// What the account may hold, by the desktop's rules (src/lib/layout-sync/music.ts); nil for songs of this phone or a home server.
    var shared: [String: Any]? {
        func isPublic(_ s: String) -> Bool {
            s.range(of: "^[\\w.-][\\w:.-]{0,180}$", options: .regularExpression) != nil
                && s.range(of: "^(local|file|sub|radio|plex|subsonic|jellyfin):", options: [.regularExpression, .caseInsensitive]) == nil
        }
        guard let connectorId, ["catalog", "youtube", "spotify", "soundcloud"].contains(connectorId), isPublic(id) else { return nil }
        let seconds = Int(durationSeconds ?? 0)
        var o: [String: Any] = ["id": id, "connectorId": connectorId, "title": title, "artist": artist, "artwork": HarborSync.portableImage(artwork) ?? "",
                                "durationSeconds": seconds, "durationLabel": durationLabel ?? (seconds > 0 ? String(format: "%d:%02d", seconds / 60, seconds % 60) : ""),
                                "explicit": explicit ?? false, "mediaKind": mediaKind == "video" ? "video" : "audio"]
        o["album"] = album
        if let sourceId, isPublic(sourceId) { o["sourceId"] = sourceId }
        return o
    }
}
struct SongList: Codable, Hashable, Identifiable, Sendable { var id: String; var name: String; var tracks: [Song] }

/// Liked songs, playlists and what was played last.
@MainActor @Observable
final class MusicShelf {
    static let shared = MusicShelf()
    private(set) var likes: [Song] = []
    private(set) var lists: [SongList] = []
    private(set) var history: [Song] = []
    /// Songs taken out of a playlist whose removal the account has not seen yet.
    private(set) var taken: [String: Set<String>] = [:]
    private struct Saved: Codable { var likes: [Song]; var lists: [SongList]; var history: [Song]; var taken: [String: Set<String>] }
    @ObservationIgnored private let file: String
    init(file: String = "music.json") {
        self.file = file
        load(file)
    }
    private func load(_ f: String) {
        let s = Files.load(Saved.self, f)
        (likes, lists, history, taken) = (s?.likes ?? [], s?.lists ?? [], s?.history ?? [], s?.taken ?? [:])
    }
    private var all: Saved { Saved(likes: likes, lists: lists, history: history, taken: taken) }
    private func save() { Files.save(all, file) }
    func swap(from old: String, to new: String) {
        Files.save(all, old + "-" + file)
        load(new + "-" + file)
        save()
    }

    func isLiked(_ id: String) -> Bool { likes.contains { $0.id == id } }
    func toggleLike(_ t: Track) {
        if isLiked(t.id) { likes.removeAll { $0.id == t.id } } else { likes.insert(Song(t), at: 0) }
        save()
        tell("like:" + t.id, t)
    }
    /// Songs of this phone and of a home server have no place in the account, so nothing is sent for them.
    private func tell(_ key: String, _ t: Track) { if Song(t).shared != nil { HarborSync.shared.edited(.music, key) } }
    func played(_ t: Track) {
        guard history.first?.id != t.id else { return }
        history = Array(([Song(t)] + history.filter { $0.id != t.id }).prefix(50))
        save()
        tell("history", t)
    }
    @discardableResult func create(_ name: String, with t: Track? = nil) -> SongList? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let l = SongList(id: UUID().uuidString.lowercased(), name: String(name.prefix(100)), tracks: t.map { [Song($0)] } ?? [])
        lists.append(l)
        save()
        HarborSync.shared.edited(.music, "list:" + l.id)
        return l
    }
    private func edit(_ id: String, _ change: (inout SongList) -> Void) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        change(&lists[i])
        save()
        HarborSync.shared.edited(.music, "list:" + id)
    }
    func rename(_ l: SongList, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { edit(l.id) { $0.name = String(name.prefix(100)) } }
    }
    func delete(_ l: SongList) {
        lists.removeAll { $0.id == l.id }
        taken[l.id] = nil
        save()
        HarborSync.shared.edited(.music, "list:" + l.id)
    }
    func add(_ t: Track, to l: SongList) {
        taken[l.id]?.remove(t.id)
        edit(l.id) { if !$0.tracks.contains(where: { $0.id == t.id }) { $0.tracks.append(Song(t)) } }
    }
    func remove(_ ids: Set<String>, from l: SongList) {
        taken[l.id, default: []].formUnion(ids)
        edit(l.id) { $0.tracks.removeAll { ids.contains($0.id) } }
    }
    func move(_ from: IndexSet, _ to: Int, in l: SongList) { edit(l.id) { $0.tracks.move(fromOffsets: from, toOffset: to) } }

    func adopt(likes new: [Song], lists other: [SongList], history played: [Song]?, removed: Set<String>) {
        let known = Set(likes.map(\.id))
        likes = likes.filter { !removed.contains("like:" + $0.id) } + new.filter { !known.contains($0.id) }.sorted { $0.title < $1.title }
        for var l in other {
            // Songs that only this phone has stay in the playlist.
            if let i = lists.firstIndex(where: { $0.id == l.id }) { l.tracks += lists[i].tracks.filter { $0.shared == nil }; lists[i] = l } else { lists.append(l) }
            taken[l.id] = nil
        }
        lists.removeAll { removed.contains("list:" + $0.id) }
        if let played {
            let theirs = Set(played.map(\.id))
            history = Array((played + history.filter { $0.shared == nil && !theirs.contains($0.id) }).prefix(50))
        }
        save()
    }

    /// Something to play for a song of the library: from the phone, the user's own server, or else a preview.
    static func find(_ t: Track) async -> Track? {
        var found = t
        if t.id.hasPrefix("file:") {
            let u = Files.documents("Music").appending(path: String(t.id.dropFirst(5)))
            found.url = u
            return FileManager.default.fileExists(atPath: u.path) ? found : nil
        }
        if t.id.hasPrefix("sub:") {
            found.url = Subsonic.saved?.url("stream", ["id": String(t.id.dropFirst(4))])
            return found.url == nil ? nil : found
        }
        if let server = Subsonic.saved, let list = try? await server.search("\(t.title) \(t.artist)"), let own = match(t, in: list) {
            found.url = own.url
            found.duration = own.duration
            return found
        }
        var preview: Track?
        if t.id.hasPrefix("deezer:track:") { preview = try? await Deezer.track(String(t.id.dropFirst(13))) }
        if preview == nil { preview = (try? await Deezer.search("\(t.artist) \(t.title)")).flatMap { match(t, in: $0) } }
        guard let preview else { return nil }
        found.url = preview.url
        found.duration = 30
        found.isPreview = true
        found.artwork = t.artwork ?? preview.artwork
        return found
    }
    /// The same title by the same artist, without "(Remastered 2011)", "feat." and the like.
    nonisolated static func match(_ t: Track, in list: [Track]) -> Track? {
        func plain(_ s: String) -> String {
            let cut = s.replacingOccurrences(of: "\\s*[\\(\\[].*?[\\)\\]]|\\s+-\\s+.*$|\\s+(feat|ft)\\.?\\s.*$", with: "", options: [.regularExpression, .caseInsensitive])
            return (cut.isEmpty ? s : cut).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        let title = plain(t.title), artist = plain(t.artist)
        return list.first { x in
            let a = plain(x.artist)
            return plain(x.title) == title && !a.isEmpty && (artist.contains(a) || a.contains(artist))
        }
    }
}

struct Album: Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var artist: String
    var artwork: URL?
}

/// Deezer's public catalog, the one Harbor uses for charts and search. It only gives 30-second previews.
enum Deezer {
    private struct Page: Decodable { var data: LossyArray<Row> }
    private struct Row: Decodable {
        struct Artist: Decodable { var name: String }
        struct AlbumInfo: Decodable { var title: String?; var cover_medium: String? }
        var id: Int; var title: String; var preview: String?; var artist: Artist; var album: AlbumInfo?
    }
    private static func tracks(_ path: String, maxAge: TimeInterval) async throws -> [Track] {
        guard let u = URL(string: "https://api.deezer.com/\(path)") else { throw URLError(.badURL) }
        return try await HTTP.json(Page.self, u, maxAge: maxAge).data.values.compactMap(track)
    }
    private static func track(_ r: Row) -> Track? {
        r.preview.flatMap { $0.isEmpty ? nil : URL(string: $0) }.map { url in
            Track(id: "deezer:track:\(r.id)", title: r.title, artist: r.artist.name, album: r.album?.title,
                         artwork: r.album?.cover_medium.flatMap(URL.init(string:)), url: url, duration: 30, isPreview: true)
        }
    }
    static func track(_ id: String) async throws -> Track? {
        guard Int(id) != nil, let u = URL(string: "https://api.deezer.com/track/\(id)") else { return nil }
        return track(try await HTTP.json(Row.self, u, maxAge: 600))
    }
    // Preview links expire, so answers are only kept briefly.
    static func chart() async throws -> [Track] { try await tracks("chart/0/tracks?limit=50", maxAge: 600) }
    static func search(_ q: String) async throws -> [Track] { try await tracks("search?q=\(HTTP.encode(q))&limit=50", maxAge: 600) }
}

/// Subsonic-compatible servers: Navidrome, Airsonic, Gonic and others.
struct Subsonic: Sendable {
    var base: String
    var user: String
    var password: String

    func url(_ method: String, _ params: [String: String] = [:], salt: String = String(UUID().uuidString.prefix(8))) -> URL? {
        let token = Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
        let all = params.merging(["u": user, "t": token, "s": salt, "v": "1.16.1", "c": "Harbor", "f": "json"]) { a, _ in a }
        let q = all.sorted { $0.key < $1.key }.map { "\($0.key)=\(HTTP.encode($0.value))" }.joined(separator: "&")
        return URL(string: "\(base)/rest/\(method)?\(q)")
    }

    struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }
    private struct Envelope: Decodable {
        struct Body: Decodable {
            struct Err: Decodable { var message: String? }
            var status: String
            var error: Err?
            var albumList2: Albums?
            var album: Songs?
            var searchResult3: Songs?
        }
        struct Albums: Decodable { var album: [Row]? }
        struct Songs: Decodable { var song: [Row]? }
        struct Row: Decodable {
            var id: String; var title: String?; var name: String?; var artist: String?; var album: String?
            var coverArt: String?; var duration: Double?
        }
        var response: Body
        enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
    }

    private func call(_ method: String, _ params: [String: String] = [:]) async throws -> Envelope.Body {
        guard let u = url(method, params) else { throw URLError(.badURL) }
        let b = try await HTTP.json(Envelope.self, u).response
        guard b.status == "ok" else { throw Failure(message: b.error?.message ?? "The server refused the login.") }
        return b
    }
    func ping() async throws { _ = try await call("ping") }
    // A fixed salt keeps the picture's address the same, so it stays in the image cache.
    func cover(_ id: String?) -> URL? { id.flatMap { url("getCoverArt", ["id": $0, "size": "400"], salt: "harborcover") } }

    func albums() async throws -> [Album] {
        try await call("getAlbumList2", ["type": "newest", "size": "60"]).albumList2?.album?.map {
            Album(id: $0.id, title: $0.name ?? $0.title ?? "Album", artist: $0.artist ?? "", artwork: cover($0.coverArt))
        } ?? []
    }
    func songs(_ album: Album) async throws -> [Track] { tracks(try await call("getAlbum", ["id": album.id]).album?.song) }
    func search(_ q: String) async throws -> [Track] {
        tracks(try await call("search3", ["query": q, "songCount": "50", "albumCount": "0", "artistCount": "0"]).searchResult3?.song)
    }
    private func tracks(_ rows: [Envelope.Row]?) -> [Track] {
        (rows ?? []).compactMap { r in
            url("stream", ["id": r.id]).map {
                Track(id: "sub:\(r.id)", title: r.title ?? "Track", artist: r.artist ?? "", album: r.album,
                      artwork: cover(r.coverArt), url: $0, duration: r.duration)
            }
        }
    }

    static var saved: Subsonic? {
        let d = UserDefaults.standard
        guard let b = d.string(forKey: "subsonic.base"), let u = d.string(forKey: "subsonic.user"),
              let p = Keychain.get("subsonic.password") else { return nil }
        return Subsonic(base: b, user: u, password: p)
    }
    static func save(_ s: Subsonic?) {
        UserDefaults.standard.set(s?.base, forKey: "subsonic.base")
        UserDefaults.standard.set(s?.user, forKey: "subsonic.user")
        Keychain.set(s?.password, "subsonic.password")
    }
}

/// Audio only, on plain AVPlayer: with the screen off, this is the cheapest way iOS can play anything.
@MainActor @Observable
final class MusicPlayer {
    static let shared = MusicPlayer()
    private(set) var queue: [Track] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var duration = 0.0
    var error: String?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var commandsReady = false

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var time: Double { player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0 }

    func play(_ tracks: [Track], at i: Int) {
        guard tracks.indices.contains(i) else { return }
        queue = tracks
        index = i
        startCurrent()
    }

    @ObservationIgnored private var finding: Task<Void, Never>?
    private func startCurrent() {
        finding?.cancel()
        guard let t = current else { return }
        Narrator.shared.stop()
        setUpOnce()
        error = nil
        guard let url = t.url else {
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            duration = t.duration ?? 0
            finding = Task {
                let found = await MusicShelf.find(t)
                guard !Task.isCancelled, current?.id == t.id else { return }
                guard let found else { error = "This song was not found on your server or as a preview."; return }
                queue[index] = found
                startCurrent()
            }
            return
        }
        MusicShelf.shared.played(t)
        let item = AVPlayerItem(url: url)
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let failed = item.status == .failed ? item.error?.localizedDescription ?? "This track could not be played." : nil
            let length = item.duration.seconds
            Task { @MainActor in
                guard let self else { return }
                if let failed { self.error = failed; self.isPlaying = false }
                else if length.isFinite, length > 0 { self.duration = length; self.publish() }
            }
        }
        duration = t.duration ?? 0
        player.replaceCurrentItem(with: item)
        resume()
        loadArtwork(t)
    }

    func resume() {
        guard current != nil else { return }
        guard player.currentItem != nil else { return startCurrent() }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        publish()
    }
    func pause() { player.pause(); isPlaying = false; publish() }
    func toggle() { isPlaying ? pause() : resume() }
    func next() {
        guard index + 1 < queue.count else { pause(); return }
        index += 1
        startCurrent()
    }
    func previous() {
        if time > 4 || index == 0 { seek(0) } else { index -= 1; startCurrent() }
    }
    func seek(_ t: Double) {
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600)) { [weak self] _ in Task { @MainActor in self?.publish() } }
    }
    func stop() {
        finding?.cancel()
        player.replaceCurrentItem(with: nil)
        queue = []
        index = 0
        isPlaying = false
        if commandsReady { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    }
    /// The video engine publishes its own Now Playing card, so music lets go of it completely.
    func pauseForVideo() {
        if current != nil { stop() }
        Narrator.shared.stop()
    }

    private func setUpOnce() {
        guard !commandsReady else { return }
        commandsReady = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(e.positionTime) }
            return .success
        }
        let n = NotificationCenter.default
        observers = [
            n.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
                let ended = note.object as? AVPlayerItem
                MainActor.assumeIsolated { if let self, ended === self.player.currentItem { self.next() } }
            },
            n.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    guard let self, self.current != nil else { return }
                    if began { self.pause() }
                    else if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { self.resume() }
                }
            },
            n.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let unplugged = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                MainActor.assumeIsolated { if unplugged, self?.isPlaying == true { self?.pause() } }
            },
        ]
    }

    @ObservationIgnored private var artwork: (id: String, art: MPMediaItemArtwork)?
    private func loadArtwork(_ t: Track) {
        guard let u = t.artwork else { return }
        Task {
            guard let image = await ImageStore.shared.image(u, maxPixel: 600), current?.id == t.id else { return }
            artwork = (t.id, Self.artwork(image))
            publish()
        }
    }
    // The system asks for the picture on its own queue, so the closure must not belong to the main actor.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// iOS advances the lock screen clock itself from these values; there is no timer here.
    private func publish() {
        guard let t = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title, MPMediaItemPropertyArtist: t.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time, MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let a = t.album { info[MPMediaItemPropertyAlbumTitle] = a }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork, artwork.id == t.id { info[MPMediaItemPropertyArtwork] = artwork.art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    static let localTypes: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "caf"]
    static func localTracks() async -> [Track] {
        var out: [Track] = []
        for u in Files.list("Music", extensions: localTypes) {
            let asset = AVURLAsset(url: u)
            let meta = (try? await asset.load(.commonMetadata)) ?? []
            func text(_ id: AVMetadataIdentifier) async -> String? {
                guard let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first else { return nil }
                return try? await item.load(.stringValue)
            }
            out.append(Track(id: "file:\(u.lastPathComponent)", title: await text(.commonIdentifierTitle) ?? u.deletingPathExtension().lastPathComponent,
                             artist: await text(.commonIdentifierArtist) ?? "On this device", album: await text(.commonIdentifierAlbumName),
                             url: u, duration: try? await asset.load(.duration).seconds))
        }
        return out
    }
}
