import Foundation
import Observation

enum Quality: String, CaseIterable, Identifiable, Codable {
    case battery, balanced, best
    var id: String { rawValue }
    var title: String {
        switch self {
        case .battery: "Battery saver (up to 720p)"
        case .balanced: "Balanced (1080p first)"
        case .best: "Best picture (4K first)"
        }
    }
}

@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()
    @ObservationIgnored private let d = UserDefaults.standard

    var quality: Quality { didSet { d.set(quality.rawValue, forKey: "quality") } }
    var audioLanguage: String { didSet { d.set(audioLanguage, forKey: "audioLanguage") } }
    var subtitleLanguage: String { didSet { d.set(subtitleLanguage, forKey: "subtitleLanguage") } }
    var subtitlesOn: Bool { didSet { d.set(subtitlesOn, forKey: "subtitlesOn") } }
    var subtitleSize: Double { didSet { d.set(subtitleSize, forKey: "subtitleSize") } }
    var autoplayNext: Bool { didSet { d.set(autoplayNext, forKey: "autoplayNext") } }
    var autoSkipIntro: Bool { didSet { d.set(autoSkipIntro, forKey: "autoSkipIntro") } }
    var backgroundAudio: Bool { didSet { d.set(backgroundAudio, forKey: "backgroundAudio") } }
    var trueBlack: Bool { didSet { d.set(trueBlack, forKey: "trueBlack") } }
    var streamingServer: String { didSet { d.set(streamingServer, forKey: "streamingServer") } }

    init() {
        d.register(defaults: ["quality": "balanced", "subtitlesOn": true, "subtitleSize": 22.0, "autoplayNext": true,
                              "autoSkipIntro": false, "backgroundAudio": false, "trueBlack": true])
        let system = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        quality = Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .balanced
        audioLanguage = d.string(forKey: "audioLanguage") ?? ""
        subtitleLanguage = d.string(forKey: "subtitleLanguage") ?? system
        subtitlesOn = d.bool(forKey: "subtitlesOn")
        subtitleSize = d.double(forKey: "subtitleSize")
        autoplayNext = d.bool(forKey: "autoplayNext")
        autoSkipIntro = d.bool(forKey: "autoSkipIntro")
        backgroundAudio = d.bool(forKey: "backgroundAudio")
        trueBlack = d.bool(forKey: "trueBlack")
        streamingServer = d.string(forKey: "streamingServer") ?? ""
    }

    /// Low Power Mode always wins over the chosen quality.
    var effectiveQuality: Quality { ProcessInfo.processInfo.isLowPowerModeEnabled ? .battery : quality }
}
