import AVFoundation
import MediaPlayer
import NaturalLanguage
import Observation
import UIKit

/// Reads books aloud with the voices of Microsoft Edge, as the desktop does. The sound arrives in blocks of about
/// a minute, a few at a time, so the radio can sleep between them. Without a network the phone's own voice reads on.
@MainActor @Observable
final class Narrator: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = Narrator()
    enum Phase: Equatable { case idle, loading, speaking, paused }
    private(set) var phase = Phase.idle
    private(set) var book: ReadableBook?
    private(set) var chapters: [BookChapter] = []
    private(set) var chapter = 0
    private(set) var paragraphs: [String] = []
    private(set) var line = 0
    private(set) var error: String?
    /// Why the phone's voice reads instead of the chosen one.
    private(set) var notice: String?
    /// 1 is the voice's normal speed.
    var speed: Double = UserDefaults.standard.object(forKey: "narrator.rate") as? Double ?? 1 {
        didSet {
            UserDefaults.standard.set(speed, forKey: "narrator.rate")
            player?.rate = Float(speed)
            if phase == .speaking, !onPhone { follow(); publish() }
        }
    }
    var isActive: Bool { phase != .idle }

    /// Paragraphs that are spoken in one piece of sound. A very long paragraph is spread over several.
    struct Block: Equatable { var lines: [Int]; var texts: [String] }
    @ObservationIgnored private var blocks: [Block] = []
    @ObservationIgnored private var clips: [Int: Task<EdgeSpeech.Clip, Error>] = [:]
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var clip: EdgeSpeech.Clip?
    @ObservationIgnored private var block = -1
    @ObservationIgnored private var follower: Task<Void, Never>?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var onPhone = false
    /// Characters spoken in a second, measured on what was heard, for the times shown.
    private(set) var pace = 15.0

    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var current: AVSpeechUtterance?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var next: (index: Int, task: Task<[String], Error>)?
    private(set) var language = "en"
    @ObservationIgnored private var commandsReady = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Text of a chapter, one entry for each paragraph.
    static func text(_ b: ReadableBook, _ c: BookChapter) async throws -> [String] {
        switch try await b.content(c) {
        case .text(let p, _): return p
        case .page(let file): return try await Task.detached { HTMLText.paragraphs(HTMLText.read(try Data(contentsOf: file))) }.value
        }
    }

    func start(_ b: ReadableBook, _ list: [BookChapter], chapter i: Int, fraction: Double, line: Int? = nil) {
        if PlayerController.shared.request != nil { PlayerController.shared.close() }
        MusicPlayer.shared.stop()
        book = b
        chapters = list
        setUpOnce()
        open(i, fraction: fraction, line: line)
    }

    private func open(_ i: Int, fraction: Double = 0, line start: Int? = nil) {
        guard let book, chapters.indices.contains(i) else { stop(); return }
        silence()
        forgetSound()
        loading?.cancel()
        chapter = i
        line = 0
        paragraphs = []
        error = nil
        // Every chapter tries the chosen voice again.
        onPhone = false
        notice = nil
        phase = .loading
        activate()
        let ready = next?.index == i ? next?.task : nil
        next = nil
        loading = Task {
            await stayAwake {
                do {
                    let list = self.chapters
                    let p: [String]
                    if let ready { p = try await ready.value } else { p = try await Self.text(book, list[i]) }
                    guard !Task.isCancelled, self.chapter == i, self.phase == .loading else { return }
                    // A cover or an empty page has nothing to read.
                    if p.isEmpty {
                        if i + 1 < list.count { self.open(i + 1) } else { self.stop() }
                        return
                    }
                    self.paragraphs = p
                    self.blocks = Self.blocks(p)
                    self.language = Self.language(p)
                    self.line = min(p.count - 1, max(0, start ?? Int(fraction * Double(p.count))))
                    if EdgeSpeech.standardVoice[self.language] == nil { self.voices = await EdgeSpeech.shared.voices() }
                    guard !Task.isCancelled, self.chapter == i, self.phase == .loading else { return }
                    // The next chapter is fetched while this one is heard, so the locked phone never falls silent.
                    if i + 1 < list.count { self.next = (i + 1, Task { try await Self.text(book, list[i + 1]) }) }
                    self.speak()
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                    self.phase = .paused
                    self.publish()
                }
            }
        }
    }
    /// iOS may put the app to sleep as soon as nothing sounds.
    private func stayAwake(_ work: @MainActor () async -> Void) async {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(id) }
        await work()
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }
    private func activate() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func resume() {
        guard book != nil else { return }
        if paragraphs.isEmpty { open(chapter); return }
        activate()
        if synth.isPaused, current != nil {
            phase = .speaking
            synth.continueSpeaking()
            publish()
        } else { speak() }
    }
    func pause() {
        guard phase == .speaking || phase == .loading, !paragraphs.isEmpty else { return }
        follower?.cancel()
        player?.pause()
        synth.pauseSpeaking(at: .immediate)
        phase = .paused
        publish()
    }
    func toggle() { phase == .speaking || phase == .loading ? pause() : resume() }
    private func restartLine() { if phase == .speaking || phase == .loading { silence(); speak() } else { silence() } }
    func skip(_ by: Int) {
        guard book != nil, !paragraphs.isEmpty else { return }
        let target = line + by
        if target >= paragraphs.count { open(chapter + 1); return }
        if target < 0 { if chapter > 0 { open(chapter - 1) } else { line = 0; restartLine() }; return }
        line = target
        restartLine()
        remember()
    }
    func jump(chapter i: Int) { open(i) }
    func jump(line i: Int) {
        guard paragraphs.indices.contains(i) else { return }
        line = i
        silence()
        resume()
    }
    func stop() {
        guard book != nil else { return }
        remember()
        loading?.cancel()
        next?.task.cancel()
        next = nil
        silence()
        forgetSound()
        book = nil
        paragraphs = []
        blocks = []
        notice = nil
        phase = .idle
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func silence() {
        current = nil
        synth.stopSpeaking(at: .immediate)
        waiting?.cancel()
        follower?.cancel()
        player?.pause()
    }
    private func forgetSound() {
        clips.values.forEach { $0.cancel() }
        clips = [:]
        player = nil
        clip = nil
        block = -1
    }

    // MARK: Speaking

    static func blocks(_ paragraphs: [String], limit: Int = 1200) -> [Block] {
        var out: [Block] = [], open = Block(lines: [], texts: []), size = 0
        func close() { if !open.lines.isEmpty { out.append(open) }; open = Block(lines: [], texts: []); size = 0 }
        for (i, p) in paragraphs.enumerated() {
            for part in split(p, limit: 3000) {
                if size > 0, size + part.utf8.count > limit { close() }
                open.lines.append(i)
                open.texts.append(part)
                size += part.utf8.count
            }
        }
        close()
        return out
    }
    /// The service takes a limited length. Cuts after a sentence, or between words.
    static func split(_ text: String, limit: Int) -> [String] {
        var out: [String] = [], rest = Substring(text)
        while rest.utf8.count > limit {
            var size = 0, end = rest.startIndex, sentence: Substring.Index?, space: Substring.Index?
            while end < rest.endIndex {
                size += rest[end].utf8.count
                if size > limit { break }
                let after = rest.index(after: end)
                if ".!?؟؛。".contains(rest[end]), size > limit / 2 { sentence = after } else if rest[end].isWhitespace { space = after }
                end = after
            }
            let cut = sentence ?? space ?? end
            out.append(rest[..<cut].trimmingCharacters(in: .whitespaces))
            rest = rest[cut...]
        }
        let last = rest.trimmingCharacters(in: .whitespaces)
        return last.isEmpty ? out : out + [last]
    }

    private func speak() {
        guard paragraphs.indices.contains(line) else { return }
        if onPhone { speakOnPhone(); return }
        guard let b = blocks.firstIndex(where: { $0.lines.contains(line) }) else { return }
        if b == block, player != nil { play() } else { load(b) }
    }
    private func play() {
        guard let player, let clip, blocks.indices.contains(block) else { return }
        // Resuming inside the paragraph goes on where it stopped.
        let i = blocks[block].lines.firstIndex(of: line) ?? 0
        let start = clip.starts[i], end = i + 1 < clip.starts.count ? clip.starts[i + 1] : clip.duration
        if !(start...max(start, end)).contains(player.currentTime) { player.currentTime = start }
        player.rate = Float(speed)
        player.play()
        phase = .speaking
        follow()
        publish()
    }
    private func load(_ b: Int, again: Bool = true) {
        waiting?.cancel()
        phase = .loading
        player = nil
        clip = nil
        block = b
        let task = fetch(b, after: nil)
        waiting = Task {
            await stayAwake {
                do {
                    let c = try await task.value
                    guard !Task.isCancelled, self.block == b else { return }
                    let p = try AVAudioPlayer(contentsOf: c.file)
                    p.delegate = self
                    p.enableRate = true
                    p.prepareToPlay()
                    self.clip = c
                    self.player = p
                    let count = self.blocks[b].texts.reduce(0) { $0 + $1.count }
                    if c.duration > 3 { self.pace = Double(count) / c.duration }
                    if self.phase == .loading { self.play() }
                    self.fetchAhead(of: b)
                } catch {
                    guard !Task.isCancelled, self.block == b else { return }
                    self.clips = [:]
                    // Sound that was asked for ahead may have failed during a short loss of the network.
                    if self.phase != .loading { self.block = -1 } else if again { self.load(b, again: false) } else { self.useThePhone() }
                }
            }
        }
    }
    private func fetch(_ b: Int, after: Task<EdgeSpeech.Clip, Error>?) -> Task<EdgeSpeech.Clip, Error> {
        if let t = clips[b] { return t }
        let texts = blocks[b].texts, voice = voiceId
        let t = Task {
            _ = try? await after?.value
            try Task.checkCancellation()
            return try await EdgeSpeech.shared.clip(texts, voice: voice)
        }
        clips[b] = t
        return t
    }
    /// Three blocks at once when the next one is missing, so the radio works in short bursts.
    private func fetchAhead(of b: Int) {
        clips = clips.filter { $0.key >= b }
        if b + 1 < blocks.count, clips[b + 1] == nil {
            var last = clips[b]
            for n in (b + 1)..<min(b + 4, blocks.count) { last = fetch(n, after: last) }
        }
        if b + 2 >= blocks.count, let task = next?.task {
            let voice = voiceId
            Task { if let first = Self.blocks(try await task.value).first { _ = try await EdgeSpeech.shared.clip(first.texts, voice: voice) } }
        }
    }
    /// Moves the marked paragraph along. Sleeps until the next one starts instead of asking the player all the time.
    private func follow() {
        follower?.cancel()
        follower = Task {
            while !Task.isCancelled, let player, let clip, player.isPlaying, blocks.indices.contains(block) {
                let now = player.currentTime, i = clip.starts.lastIndex { $0 <= now + 0.03 } ?? 0
                let l = blocks[block].lines[i]
                if l != line { line = l; if l % 5 == 0 { remember() } }
                guard i + 1 < clip.starts.count else { return }
                try? await Task.sleep(for: .seconds(max(0.05, (clip.starts[i + 1] - now) / speed)))
            }
        }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) {
        let id = ObjectIdentifier(p)
        Task { @MainActor in
            guard let player, ObjectIdentifier(player) == id, phase == .speaking else { return }
            follower?.cancel()
            if block + 1 < blocks.count {
                line = blocks[block + 1].lines[0]
                load(block + 1)
            } else { endOfChapter() }
        }
    }
    private func endOfChapter() {
        if chapter + 1 < chapters.count { open(chapter + 1) } else {
            line = max(0, paragraphs.count - 1)
            stop()
        }
    }

    // MARK: The phone's own voice

    private func useThePhone() {
        clips.values.forEach { $0.cancel() }
        clips = [:]
        guard Self.phoneVoice(language) != nil else {
            error = "Microsoft's voices could not be reached, and this phone has no voice for the language of this book."
            phase = .paused
            publish()
            return
        }
        onPhone = true
        notice = "Microsoft's voices could not be reached. The phone's voice reads until the next chapter."
        speakOnPhone()
    }
    private func speakOnPhone() {
        phase = .speaking
        let u = AVSpeechUtterance(string: paragraphs[line])
        u.voice = Self.phoneVoice(language)
        let normal = AVSpeechUtteranceDefaultSpeechRate
        u.rate = Float(speed) < 1 ? normal * (0.4 + 0.6 * Float(speed)) : min(AVSpeechUtteranceMaximumSpeechRate, normal * (1 + 0.25 * (Float(speed) - 1)))
        u.postUtteranceDelay = 0.12
        current = u
        synth.speak(u)
        publish()
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in
            guard let current, ObjectIdentifier(current) == id, phase == .speaking else { return }
            self.current = nil
            if line + 1 < paragraphs.count {
                line += 1
                speakOnPhone()
                if line % 5 == 0 { remember() }
            } else { endOfChapter() }
        }
    }
    static func phoneVoice(_ lang: String) -> AVSpeechSynthesisVoice? {
        let code = String(lang.prefix(2))
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) && !$0.voiceTraits.contains(.isNoveltyVoice) }
        if let best = all.max(by: { $0.quality.rawValue < $1.quality.rawValue }), best.quality != .default { return best }
        return AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first { $0.hasPrefix(code) } ?? code) ?? all.first
    }

    private func remember() {
        guard let book, chapters.indices.contains(chapter), !paragraphs.isEmpty else { return }
        BookShelf.shared.record(book.id, chapters[chapter], index: chapter, of: chapters.count, fraction: Double(line) / Double(max(1, paragraphs.count - 1)),
                                 line: book.root == nil ? line : nil)
    }

    // MARK: Voices

    static func language(_ p: [String]) -> String {
        NLLanguageRecognizer.dominantLanguage(for: p.prefix(12).joined(separator: " "))?.rawValue ?? "en"
    }
    private(set) var voices = EdgeVoice.standard
    func loadVoices() async { voices = await EdgeSpeech.shared.voices() }

    /// The choice is kept for each language, so a book in another language does not get the wrong voice.
    var voiceId: String { Self.voice(language, among: voices) }
    static func voice(_ lang: String, among all: [EdgeVoice]) -> String {
        let code = String(lang.prefix { $0 != "-" })
        if let id = UserDefaults.standard.string(forKey: "narrator.edge.\(code)") { return id }
        if let id = EdgeSpeech.standardVoice[code] { return id }
        let fitting = all.filter { $0.language == code || (code == "no" && $0.language == "nb") }
        let mine = fitting.filter { v in Locale.preferredLanguages.contains { v.locale == $0 } }
        // French of France rather than of Belgium.
        let home = fitting.filter { $0.locale.lowercased() == "\(code)-\(code)" }
        for group in [mine, home, fitting] {
            if let v = group.first(where: { $0.gender == "Female" }) ?? group.first { return v.id }
        }
        return "en-US-AvaNeural"
    }
    func choose(_ v: EdgeVoice) {
        UserDefaults.standard.set(v.id, forKey: "narrator.edge.\(language.prefix { $0 != "-" })")
        guard book != nil else { return }
        onPhone = false
        notice = nil
        let wasOn = phase == .speaking || phase == .loading
        silence()
        forgetSound()
        if wasOn { speak() }
    }
    /// The language of a book that is open but not read aloud yet.
    func prepare(language l: String) { if book == nil { language = l } }

    // MARK: Times

    /// Estimated seconds before the marked paragraph and in the whole chapter.
    var times: (now: Double, total: Double) {
        let counts = paragraphs.map(\.count)
        return (Double(counts.prefix(line).reduce(0, +)) / pace / speed, Double(counts.reduce(0, +)) / pace / speed)
    }

    // MARK: Lock screen

    private func setUpOnce() {
        guard !commandsReady else { return }
        commandsReady = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ run: @escaping (Narrator) -> Void) {
            command.addTarget { [weak self] _ in
                guard let self, self.isActive else { return .noActionableNowPlayingItem }
                run(self)
                return .success
            }
        }
        on(c.playCommand) { $0.resume() }
        on(c.pauseCommand) { $0.pause() }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.nextTrackCommand) { $0.skip(1) }
        on(c.previousTrackCommand) { $0.skip(-1) }
        let n = NotificationCenter.default
        observers = [
            n.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    guard let self, self.isActive else { return }
                    if began { self.pause() }
                    else if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { self.resume() }
                }
            },
            n.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let unplugged = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                MainActor.assumeIsolated { if unplugged { self?.pause() } }
            },
        ]
    }
    private func publish() {
        guard let book, chapters.indices.contains(chapter) else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: chapters[chapter].title, MPMediaItemPropertyArtist: book.title,
            MPNowPlayingInfoPropertyPlaybackRate: phase == .paused ? 0.0 : 1.0,
        ]
    }
}

/// Plain paragraphs of an EPUB page, for reading aloud.
enum HTMLText {
    static func read(_ d: Data) -> String { String(data: d, encoding: .utf8) ?? String(data: d, encoding: .windowsCP1252) ?? "" }

    static func paragraphs(_ html: String) -> [String] {
        func cut(_ s: String, _ pattern: String, _ with: String) -> String {
            s.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        var s = cut(html, "<!--[\\s\\S]*?-->", "")
        for t in ["head", "script", "style", "svg", "math"] { s = cut(s, "<\(t)[\\s>][\\s\\S]*?</\(t)>", " ") }
        s = cut(s, "</?(p|div|h[1-6]|li|ul|ol|blockquote|section|article|tr|table|hr|figure|figcaption|dt|dd|pre|body)(\\s[^>]*)?/?>", "\u{1}")
        s = cut(s, "<br\\s*/?>", " ")
        s = cut(s, "<[^>]+>", "")
        return s.split(separator: "\u{1}").map { cut(decode(String($0)), "\\s+", " ").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
    }

    private static let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "—", "ndash": "–", "hellip": "…",
                                "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "eacute": "é", "egrave": "è", "agrave": "à", "ccedil": "ç",
                                "ouml": "ö", "uuml": "ü", "auml": "ä", "szlig": "ß", "copy": "©", "shy": "", "pound": "£"]
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            guard let end = tail.prefix(10).firstIndex(of: ";") else { out += "&"; rest = tail; continue }
            let name = tail[..<end]
            var value: String?
            if name.hasPrefix("#") {
                let n = name.dropFirst()
                let code = n.first?.lowercased() == "x" ? UInt32(n.dropFirst(), radix: 16) : UInt32(n)
                value = code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else { value = names[String(name)] }
            if let value { out += value; rest = tail[tail.index(after: end)...] } else { out += "&"; rest = tail }
        }
        return out + rest
    }
}
