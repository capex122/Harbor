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
    var url: URL
    var duration: Double?
    var isPreview = false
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
        return try await HTTP.json(Page.self, u, maxAge: maxAge).data.values.compactMap { r in
            guard let p = r.preview, !p.isEmpty, let url = URL(string: p) else { return nil }
            return Track(id: "deezer:\(r.id)", title: r.title, artist: r.artist.name, album: r.album?.title,
                         artwork: r.album?.cover_medium.flatMap(URL.init(string:)), url: url, duration: 30, isPreview: true)
        }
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
    private func cover(_ id: String?) -> URL? { id.flatMap { url("getCoverArt", ["id": $0, "size": "400"], salt: "harborcover") } }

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

    private func startCurrent() {
        guard let t = current else { return }
        Narrator.shared.stop()
        setUpOnce()
        error = nil
        let item = AVPlayerItem(url: t.url)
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
