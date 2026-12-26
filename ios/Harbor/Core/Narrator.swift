import AVFoundation
import MediaPlayer
import NaturalLanguage
import Observation
import UIKit

/// Reads books aloud with the voices of the phone. Nothing is sent anywhere and no download is needed, so it also
/// works without a network and costs far less battery than streamed speech.
@MainActor @Observable
final class Narrator: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Narrator()
    enum Phase: Equatable { case idle, loading, speaking, paused }
    private(set) var phase = Phase.idle
    private(set) var book: ReadableBook?
    private(set) var chapters: [BookChapter] = []
    private(set) var chapter = 0
    private(set) var paragraphs: [String] = []
    private(set) var line = 0
    private(set) var error: String?
    /// 0 is slow, 1 is fast; 0.5 is the voice's normal speed.
    var speed: Double = UserDefaults.standard.object(forKey: "narrator.speed") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(speed, forKey: "narrator.speed") }
    }
    var isActive: Bool { phase != .idle }

    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var current: AVSpeechUtterance?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var next: (index: Int, task: Task<[String], Error>)?
    @ObservationIgnored private var language = "en"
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

    func start(_ b: ReadableBook, _ list: [BookChapter], chapter i: Int, fraction: Double) {
        if PlayerController.shared.request != nil { PlayerController.shared.close() }
        MusicPlayer.shared.stop()
        book = b
        chapters = list
        setUpOnce()
        open(i, fraction: fraction)
    }

    private func open(_ i: Int, fraction: Double = 0) {
        guard let book, chapters.indices.contains(i) else { stop(); return }
        silence()
        loading?.cancel()
        chapter = i
        line = 0
        paragraphs = []
        error = nil
        phase = .loading
        let ready = next?.index == i ? next?.task : nil
        next = nil
        loading = Task {
            do {
                let list = chapters
                let p: [String]
                if let ready { p = try await ready.value } else { p = try await Self.text(book, list[i]) }
                guard !Task.isCancelled, self.chapter == i, self.phase == .loading else { return }
                // A cover or an empty page has nothing to read.
                if p.isEmpty {
                    if i + 1 < list.count { open(i + 1) } else { stop() }
                    return
                }
                paragraphs = p
                language = Self.language(p)
                line = min(p.count - 1, Int(fraction * Double(p.count)))
                // The next chapter is fetched while this one is heard, so the locked phone never falls silent.
                if i + 1 < list.count { next = (i + 1, Task { try await Self.text(book, list[i + 1]) }) }
                resume()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                phase = .paused
                publish()
            }
        }
    }

    func resume() {
        guard book != nil else { return }
        if paragraphs.isEmpty { open(chapter); return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        phase = .speaking
        if synth.isPaused, current != nil { synth.continueSpeaking() } else { speak() }
        publish()
    }
    func pause() {
        guard phase == .speaking else { return }
        synth.pauseSpeaking(at: .immediate)
        phase = .paused
        publish()
    }
    func toggle() { phase == .speaking ? pause() : resume() }
    /// Used after the voice or the speed changed.
    func restartLine() { if phase == .speaking { silence(); speak() } else { silence() } }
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
        book = nil
        paragraphs = []
        phase = .idle
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func silence() {
        current = nil
        synth.stopSpeaking(at: .immediate)
    }
    private func speak() {
        guard paragraphs.indices.contains(line) else { return }
        let u = AVSpeechUtterance(string: paragraphs[line])
        u.voice = Self.voice(language)
        let low = AVSpeechUtteranceDefaultSpeechRate * 0.7, normal = AVSpeechUtteranceDefaultSpeechRate, high = AVSpeechUtteranceDefaultSpeechRate * 1.25
        u.rate = speed < 0.5 ? low + (normal - low) * Float(speed * 2) : normal + (high - normal) * Float(speed * 2 - 1)
        u.postUtteranceDelay = 0.12
        current = u
        synth.speak(u)
    }
    private func finished() {
        guard phase == .speaking else { return }
        if line + 1 < paragraphs.count {
            line += 1
            speak()
            if line % 5 == 0 { remember() }
        } else if chapter + 1 < chapters.count { open(chapter + 1) } else {
            remember()
            stop()
        }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in if let current, ObjectIdentifier(current) == id { self.current = nil; finished() } }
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
    /// Best sounding first. The more natural ones are downloads the user makes in the iOS settings.
    static func voices(_ lang: String) -> [AVSpeechSynthesisVoice] {
        let code = String(lang.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }
    static func voice(_ lang: String) -> AVSpeechSynthesisVoice? {
        let code = String(lang.prefix(2))
        if let id = UserDefaults.standard.string(forKey: "narrator.voice.\(code)"), let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        let all = voices(code)
        if let best = all.first, best.quality != .default { return best }
        return AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first { $0.hasPrefix(code) } ?? code) ?? all.first
    }
    var bookVoices: [AVSpeechSynthesisVoice] { Self.voices(language) }
    var voiceId: String {
        get { Self.voice(language)?.identifier ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "narrator.voice.\(language.prefix(2))"); restartLine() }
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
            MPNowPlayingInfoPropertyPlaybackRate: phase == .speaking ? 1.0 : 0.0,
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
