import AetherEngine
import AVFoundation
import Combine
import MediaPlayer
import Observation
import SwiftUI

/// Everything the player needs to know about one thing to play.
struct PlayRequest: Identifiable {
    let id = UUID()
    var title: String
    var subtitle: String?
    var artwork: String?
    var url: URL
    var headers: [String: String] = [:]
    var isLive = false
    var meta: Meta?
    var video: Video?
    var startAt: Double?
    var subtitles: [SubtitleFile] = []
    var bingeGroup: String?
    var sourceName: String?
    /// Tried in order when this source fails.
    var alternatives: [RankedStream] = []

    @MainActor static func make(_ s: RankedStream, meta: Meta, video: Video, alternatives: [RankedStream]) -> PlayRequest? {
        guard let url = SourceFinder.playURL(s.item) else { return nil }
        let isEpisode = video.id != meta.id && video.episode != nil
        return PlayRequest(
            title: meta.name,
            subtitle: isEpisode ? [video.code, video.title].compactMap { $0 }.joined(separator: " · ") : nil,
            artwork: meta.background ?? meta.poster, url: url, headers: s.item.headers,
            isLive: meta.type == "tv" || meta.type == "channel", meta: meta, video: video,
            startAt: Library.shared.resumePosition(meta.id, videoId: video.id),
            subtitles: s.item.subtitles, bingeGroup: s.item.bingeGroup,
            sourceName: [s.item.addonName, s.info.resolution.label].joined(separator: " · "),
            alternatives: alternatives.filter { a in
                // A torrent that was opened through a debrid service has got a link since.
                let isSame = a.item.infoHash != nil && a.item.infoHash == s.item.infoHash && a.item.fileIdx == s.item.fileIdx
                return a.id != s.id && !isSame && SourceFinder.isPlayable(a.item)
            })
    }
}

/// Owns the one playback engine of the app.
///
/// Battery: AetherEngine decodes in hardware and lets AVPlayer present the picture, so MKV files take Apple's
/// low-power path too. This class adds the rest: the engine only exists once something has played, nothing polls
/// while paused, progress is written every 15 s instead of every tick, the screen may sleep when paused, and
/// video stops in the background unless the user wants its audio.
@MainActor @Observable
final class PlayerController {
    static let shared = PlayerController()

    @ObservationIgnored private(set) var engine: AetherEngine?
    @ObservationIgnored private(set) var pip: PictureInPictureSession?
    @ObservationIgnored private var bag: Set<AnyCancellable> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var handledFailure = -1

    private(set) var request: PlayRequest?
    var isPresented = false
    private(set) var phase: PlaybackPhase = .idle
    private(set) var duration = 0.0
    private(set) var hasPicture = false
    private(set) var audioTracks: [TrackInfo] = []
    private(set) var subtitleTracks: [TrackInfo] = []
    private(set) var activeAudio: Int?
    private(set) var activeSubtitle: Int?
    private(set) var segments: [SkipSegment] = []
    private(set) var pipPossible = false
    private(set) var pipActive = false
    private(set) var notice: String?
    private(set) var failure: String?
    private(set) var isFindingNext = false
    private(set) var rate: Float = 1
    var fills = false { didSet { engine?.videoGravity = fills ? .resizeAspectFill : .resizeAspect } }

    var isPlaying: Bool {
        switch phase { case .playing, .rebuffering, .stalled: true; default: false }
    }
    var isWaiting: Bool {
        switch phase { case .loading, .rebuffering, .stalled, .seeking: true; default: isFindingNext }
    }
    var nextVideo: Video? {
        guard let r = request, let m = r.meta, let v = r.video else { return nil }
        return m.nextVideo(after: v.id)
    }

    // MARK: Start and stop

    func play(_ r: PlayRequest) {
        guard !ProfileGate.shared.isTimeUp else { return }
        attempts = 0
        start(r)
    }

    private func start(_ r: PlayRequest) {
        MusicPlayer.shared.pauseForVideo()
        saveProgress(final: true)
        generation += 1
        let mine = generation
        request = r
        isPresented = true
        failure = nil
        segments = []
        hasPicture = false
        duration = 0
        audioTracks = []
        subtitleTracks = []
        activeAudio = nil
        activeSubtitle = nil
        phase = .loading
        loadTask?.cancel()
        loadTask = Task { await load(r, mine) }
    }

    private func prepareEngine() throws -> AetherEngine {
        if let engine { return engine }
        let e = try AetherEngine()
        e.nativeAudioSessionActivationEnabled = true
        e.ownsVideoNowPlayingSession = true
        e.ownsVideoNowPlayingCommands = true
        e.ownsSoftwareNowPlaying = true
        observe(e)
        let p = PictureInPictureSession(engine: e)
        p.canStartAutomaticallyFromInline = true
        p.onRestoreUserInterface = { [weak self] done in
            self?.isPresented = true
            done(true)
        }
        p.$isPossible.sink { [weak self] in self?.pipPossible = $0 }.store(in: &bag)
        p.$isActive.sink { [weak self] in self?.pipActive = $0 }.store(in: &bag)
        pip = p
        engine = e
        return e
    }

    private func observe(_ e: AetherEngine) {
        e.$playbackPhase.removeDuplicates().sink { [weak self] in self?.phaseChanged($0) }.store(in: &bag)
        e.$duration.removeDuplicates().sink { [weak self] in self?.duration = $0 }.store(in: &bag)
        e.$hasFirstFrameReadyForDisplay.removeDuplicates().sink { [weak self] in self?.pictureChanged($0) }.store(in: &bag)
        e.$audioTracks.removeDuplicates().sink { [weak self] in self?.audioTracks = $0 }.store(in: &bag)
        e.$subtitleTracks.removeDuplicates().sink { [weak self] in self?.subtitleTracks = $0 }.store(in: &bag)
        e.$activeAudioTrackIndex.removeDuplicates().sink { [weak self] in self?.activeAudio = $0 }.store(in: &bag)
        e.$activeSubtitleTrackIndex.removeDuplicates().sink { [weak self] in self?.activeSubtitle = $0 }.store(in: &bag)
    }

    private func load(_ r: PlayRequest, _ mine: Int) async {
        do {
            let e = try prepareEngine()
            let s = AppSettings.shared
            e.backgroundPlaybackEnabled = s.backgroundAudio
            e.videoGravity = fills ? .resizeAspectFill : .resizeAspect
            e.setNowPlayingInfo(nowPlaying(r))
            var o = LoadOptions()
            o.httpHeaders = r.headers
            if !s.audioLanguage.isEmpty { o.preferredAudioLanguages = [s.audioLanguage] }
            if s.subtitlesOn { o.preferredSubtitleLanguages = [s.subtitleLanguage] }
            o.externalSubtitles = r.subtitles.prefix(12).compactMap(Self.external)
            if r.isLive {
                o.isLive = true
                o.nativeRemoteHLS = r.url.path.lowercased().hasSuffix(".m3u8")
            }
            _ = try await e.load(url: r.url, startPosition: r.isLive ? nil : r.startAt, options: o)
            guard mine == generation else { return }
            if rate != 1 { e.setRate(rate) }
            await addExtras(e, r, mine)
        } catch is CancellationError {
            // A newer load replaced this one.
        } catch {
            fail(error.localizedDescription, mine)
        }
    }

    private nonisolated static func external(_ f: SubtitleFile) -> ExternalSubtitleTrack? {
        URL(string: f.url).map { ExternalSubtitleTrack(url: $0, name: Lang.name(f.lang), language: Lang.code(f.lang)) }
    }

    /// Subtitles from addons and the skip times. Both come after the picture, never before it.
    private func addExtras(_ e: AetherEngine, _ r: PlayRequest, _ mine: Int) async {
        guard let meta = r.meta, let video = r.video, !r.isLive else { return }
        async let files = AddonClient.subtitles(AddonStore.shared.enabled, type: SourceFinder.streamType(meta), id: video.id)
        async let times = SkipTimes.fetch(metaId: meta.id, video: video, duration: e.duration)
        let found = await files
        guard mine == generation else { return }
        let wanted = AppSettings.shared.subtitleLanguage
        var perLanguage: [String: Int] = [:]
        var first: TrackInfo?
        let sorted = found.sorted { (Lang.code($0.lang) == wanted ? 0 : 1) < (Lang.code($1.lang) == wanted ? 0 : 1) }
        for f in sorted {
            guard let code = Lang.code(f.lang), code == wanted || code == "en" || Lang.common.contains(code) else { continue }
            let n = perLanguage[code, default: 0] + 1
            guard n <= (code == wanted ? 8 : 2), let url = URL(string: f.url) else { continue }
            perLanguage[code] = n
            let track = e.addExternalSubtitleTrack(ExternalSubtitleTrack(
                url: url, name: n == 1 ? Lang.name(code) : "\(Lang.name(code)) \(n)", language: code))
            if first == nil, code == wanted { first = track }
        }
        if AppSettings.shared.subtitlesOn, e.activeSubtitleTrackIndex == nil, let first {
            e.selectSubtitleTrack(index: first.id)
        }
        let result = await times
        guard mine == generation else { return }
        segments = result
    }

    func close() {
        saveProgress(final: true)
        generation += 1
        loadTask?.cancel()
        progressTask?.cancel()
        progressTask = nil
        pip?.stop()
        engine?.stop()
        isPresented = false
        request = nil
        phase = .idle
        isFindingNext = false
        notice = nil
        UIApplication.shared.isIdleTimerDisabled = false
        Library.shared.flush()
    }

    // MARK: Events

    private func phaseChanged(_ p: PlaybackPhase) {
        guard request != nil else { return }
        phase = p
        UIApplication.shared.isIdleTimerDisabled = isPlaying || p == .loading || p == .seeking
        switch p {
        case .playing:
            startProgressTimer()
        case .paused:
            progressTask?.cancel()
            progressTask = nil
            saveProgress(final: true)
        case .ended:
            progressTask?.cancel()
            progressTask = nil
            ended()
        case .error(let message):
            fail(message, generation)
        default:
            break
        }
    }

    private func pictureChanged(_ ready: Bool) {
        hasPicture = ready
        if ready { attempts = 0; notice = nil }
    }

    /// Moves on to the next source, at most three times in a row, then tells the user.
    private func fail(_ message: String, _ mine: Int) {
        guard mine == generation, handledFailure != mine, let r = request else { return }
        handledFailure = mine
        progressTask?.cancel()
        progressTask = nil
        let resumeAt = hasPicture ? (engine?.currentTime ?? r.startAt) : r.startAt
        if attempts < 3, !r.alternatives.isEmpty { notice = "That source did not play. Trying another one." }
        Task { await tryNext(r, message, resumeAt, mine) }
    }
    private func tryNext(_ r: PlayRequest, _ message: String, _ resumeAt: Double?, _ mine: Int) async {
        var left = r.alternatives
        while attempts < 3, let meta = r.meta, let video = r.video, !left.isEmpty {
            attempts += 1
            let next = left.removeFirst()
            let opened = try? await SourceFinder.open(next, video)
            guard mine == generation else { return }
            if let opened, var retry = PlayRequest.make(opened, meta: meta, video: video, alternatives: left) {
                retry.startAt = resumeAt
                return start(retry)
            }
        }
        failure = message
        notice = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func ended() {
        guard let r = request else { return }
        if r.isLive { return fail("The channel stopped sending.", generation) }
        if let meta = r.meta, let video = r.video, duration > 60 {
            Library.shared.record(meta, video: video, position: duration, duration: duration, final: true)
        }
        if AppSettings.shared.autoplayNext, nextVideo != nil { playNext() } else { close() }
    }

    func retry() {
        guard var r = request else { return }
        r.startAt = r.meta.flatMap { m in r.video.flatMap { Library.shared.resumePosition(m.id, videoId: $0.id) } } ?? r.startAt
        play(r)
    }

    func playNext() {
        guard let r = request, let meta = r.meta, let next = nextVideo, !isFindingNext else { return }
        isFindingNext = true
        let mine = generation
        Task {
            let list = await SourceFinder.playable(meta, videoId: next.id, bingeGroup: r.bingeGroup)
            var best: RankedStream?
            for s in list.prefix(3) where best == nil && mine == generation { best = try? await SourceFinder.open(s, next) }
            isFindingNext = false
            guard mine == generation else { return }
            if let best, let req = PlayRequest.make(best, meta: meta, video: next, alternatives: list) {
                play(req)
            } else {
                engine?.pause()
                failure = "No source was found for the next episode."
            }
        }
    }

    // MARK: Transport

    func toggle() {
        guard failure == nil else { return }
        engine?.togglePlayPause()
    }

    func seek(to t: Double) {
        guard let engine, request?.isLive != true else { return }
        let target = min(max(0, t), max(0, duration - 1))
        Task { await engine.seek(to: target) }
    }

    func skip(_ delta: Double) { seek(to: (engine?.currentTime ?? 0) + delta) }

    func setRate(_ r: Float) { rate = r; engine?.setRate(r) }

    func selectAudio(_ t: TrackInfo) {
        if let code = Lang.code(t.language) { AppSettings.shared.audioLanguage = code }
        engine?.selectAudioTrack(index: t.id)
    }

    func selectSubtitle(_ t: TrackInfo?) {
        AppSettings.shared.subtitlesOn = t != nil
        guard let t else { engine?.clearSubtitle(); return }
        if let code = Lang.code(t.language) { AppSettings.shared.subtitleLanguage = code }
        engine?.selectSubtitleTrack(index: t.id)
    }

    // MARK: Progress

    private func startProgressTimer() {
        guard progressTask == nil else { return }
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15), tolerance: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.saveProgress(final: false)
                ProfileGate.shared.watched(15)
            }
        }
    }

    func saveProgress(final: Bool) {
        guard hasPicture, let engine, let r = request, !r.isLive, let meta = r.meta, let video = r.video else { return }
        Library.shared.record(meta, video: video, position: engine.currentTime, duration: duration, final: final)
    }

    private func nowPlaying(_ r: PlayRequest) -> [String: Any] {
        var info: [String: Any] = [MPMediaItemPropertyTitle: r.subtitle ?? r.title]
        if r.subtitle != nil { info[MPMediaItemPropertyArtist] = r.title }
        if r.isLive { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        return info
    }
}
