import Foundation
import VideoToolbox

/// What a release name says about a stream. A compact port of harbor-core/src/parser.rs.
struct StreamInfo: Hashable {
    enum Resolution: Int, Comparable, CaseIterable {
        case sd = 0, p480 = 480, p720 = 720, p1080 = 1080, uhd = 2160
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        var label: String {
            switch self { case .sd: "SD"; case .p480: "480p"; case .p720: "720p"; case .p1080: "1080p"; case .uhd: "4K" }
        }
    }
    enum Codec: String { case hevc = "HEVC", avc = "H.264", av1 = "AV1", vp9 = "VP9", other = "" }

    var resolution: Resolution = .sd
    var hdr: String?
    var codec: Codec = .other
    var audio: String?
    var isTheaterRip = false
    var isRemux = false
    var cached = false
    /// The add-on says that a service would have to download it first.
    var waits = false
    /// A message of the add-on, such as an error or a rating, in the place of a source.
    var isNotice = false
    var size: Int64?
    var seeders: Int?

    private static func rx(_ p: String) -> NSRegularExpression {
        // Patterns are literals covered by the unit tests.
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }

    private static let uhd = rx(#"\b(2160p?|4k|uhd)\b"#)
    private static let p1080 = rx(#"\b(1080[pi]?|fhd|full ?hd)\b"#)
    private static let p720 = rx(#"\b(720p?|hd)\b"#)
    private static let p480 = rx(#"\b(480p?|576p?)\b"#)
    private static let dv = rx(#"\b(dv|dovi|dolby[ ._-]?vision)\b"#)
    private static let hdr10p = rx(#"\bhdr10(\+|plus)"#)
    private static let hdr = rx(#"\b(hdr10|hdr|hlg)\b"#)
    private static let hevc = rx(#"\b(hevc|[xh][ ._-]?265)\b"#)
    private static let avc = rx(#"\b(avc|[xh][ ._-]?264)\b"#)
    private static let av1 = rx(#"\bav1\b"#)
    private static let vp9 = rx(#"\bvp9\b"#)
    private static let rip = rx(#"\b(cam|hdcam|hd[ ._-]cam|camrip|tsrip|telesync|hdts|hd[ ._-]ts|telecine|hdtc|hqcam|scr|screener|dvdscr)\b"#)
    private static let remux = rx(#"\bremux\b"#)
    private static let cachedMark = rx(#"(⚡|\[(rd|tb|ad|pm|dl)\+\]|\bcached\b|\binstant\b)"#)
    private static let uncachedMark = rx(#"([⏳⬇⏬]|\buncached\b|\bnot (cached|ready)\b|download\])"#)
    private static let sizeRx = rx(#"(\d+(?:[.,]\d+)?)\s?(tb|gb|gib|mb|mib)\b"#)
    private static let seedRx = rx(#"(?:👤|👥|seeders?:?|\bs:)\s?(\d+)"#)
    private static let noticeMark = rx(#"[ℹ❌⚠🚫⛔❗🛑📢]"#)
    private static let noticeWords = rx(#"\b(debrid (provider|account|service)|not available|unavailable|disabled|no (streams?|results?|sources?)|filtered|rate.?limit(ed)?|too many requests|expired|expires in|days? left|quota|api.?key|not configured|invalid|unauthori[sz]ed|forbidden|timed? ?out|failed|error|maintenance|ratings?)\b|\b\d+([.,]\d+)?/10\b"#)
    private static let noticeSure = rx(#"\b(select this stream|retry this title|sync(ing)? (your )?debrid|(debrid )?searches disabled|use a debrid provider)\b"#)
    private static let audioKinds: [(String, NSRegularExpression)] = [
        ("Atmos", rx(#"\batmos\b"#)), ("TrueHD", rx(#"\btrue[ ._-]?hd\b"#)),
        ("DTS-HD", rx(#"\bdts[ ._-]?(hd|x|ma)"#)), ("DTS", rx(#"\bdts\b"#)),
        ("DD+", rx(#"(\bddp|\bdd\+|\be-?ac-?3\b)"#)), ("AC3", rx(#"(\bac-?3\b|\bdd[ ._]?[257][ ._][01])"#)),
        ("AAC", rx(#"\baac"#)), ("Opus", rx(#"\bopus\b"#)), ("FLAC", rx(#"\bflac\b"#)),
    ]

    static func parse(_ s: StreamItem) -> StreamInfo {
        // Some add-ons write "4K" and "1080p" in decorative letters.
        let raw = [s.name, s.title, s.filename].compactMap { $0 }.joined(separator: "\n")
        let text = raw.precomposedStringWithCompatibilityMapping
        var i = StreamInfo()
        if has(uhd, text) { i.resolution = .uhd }
        else if has(p1080, text) { i.resolution = .p1080 }
        else if has(p720, text) { i.resolution = .p720 }
        else if has(p480, text) { i.resolution = .p480 }
        i.hdr = has(dv, text) ? "Dolby Vision" : has(hdr10p, text) ? "HDR10+" : has(hdr, text) ? "HDR" : nil
        i.codec = has(av1, text) ? .av1 : has(hevc, text) ? .hevc : has(avc, text) ? .avc : has(vp9, text) ? .vp9 : .other
        i.audio = audioKinds.first { has($0.1, text) }?.0
        i.isTheaterRip = has(rip, text)
        i.isRemux = has(remux, text)
        i.waits = has(uncachedMark, text)
        i.cached = has(cachedMark, text) && !i.waits
        if let bytes = s.videoSize, bytes > 0 {
            i.size = Int64(bytes)
        } else if let g = groups(sizeRx, text), let n = Double(g[0].replacingOccurrences(of: ",", with: ".")) {
            let unit = g[1].lowercased()
            i.size = Int64(n * (unit.hasPrefix("t") ? 1_099_511_627_776 : unit.hasPrefix("g") ? 1_073_741_824 : 1_048_576))
        }
        i.seeders = groups(seedRx, text).flatMap { Int($0[0]) }
        let isBare = i.resolution == .sd && i.codec == .other && i.audio == nil && i.size == nil && s.filename == nil
        i.isNotice = s.infoHash == nil && (has(noticeSure, text) || isBare && (has(noticeMark, raw) || has(noticeWords, text)))
        return i
    }

    var badges: [String] {
        [resolution == .sd ? nil : resolution.label, hdr, codec == .other ? nil : codec.rawValue, audio,
         isRemux ? "REMUX" : nil, isTheaterRip ? "Theater rip" : nil].compactMap { $0 }
    }
}

struct RankedStream: Identifiable, Hashable {
    var item: StreamItem
    var info: StreamInfo
    var score: Double
    /// The debrid service that can play this torrent at once.
    var readyAt: Debrid.Service?
    var id: String { "\(item.addonIndex)|\(item.url ?? item.infoHash ?? item.externalUrl ?? item.ytId ?? "")|\(item.fileIdx ?? -1)|\(item.title ?? "")" }
}

/// Harbor's ranking (src/lib/streams/scoring), with one addition for a phone: the quality preference decides
/// how resolution counts, and a codec without a hardware decoder is pushed down because software decoding is
/// what empties a battery during video.
struct StreamRanker {
    var quality: Quality
    var preferredBingeGroup: String?
    var canPlayTorrents = false
    /// Torrents a debrid service of the user can play at once, and those that none of them has.
    var ready: [String: Debrid.Service] = [:]
    var missing: Set<String> = []
    var hardwareAV1 = StreamRanker.deviceHasAV1

    static let deviceHasAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

    func rank(_ items: [StreamItem]) -> [RankedStream] {
        var seen = Set<String>()
        return items.compactMap { item -> RankedStream? in
            guard item.url != nil || item.infoHash != nil || item.externalUrl != nil || item.ytId != nil else { return nil }
            let info = StreamInfo.parse(item)
            let r = RankedStream(item: item, info: info, score: score(item, info), readyAt: item.url == nil ? item.infoHash.flatMap { ready[$0] } : nil)
            return seen.insert(r.id).inserted ? r : nil
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.item.addonIndex < $1.item.addonIndex }
    }

    func score(_ s: StreamItem, _ i: StreamInfo) -> Double {
        var n = 0.0
        if i.isNotice { n -= 400 }
        // A direct link plays at once unless the add-on says otherwise, whether or not it praises itself as cached.
        if s.url != nil { n += i.waits ? 29 : 64 }
        else if let h = s.infoHash {
            if ready[h] != nil { n += 64 }
            else if !canPlayTorrents { n -= 200 }
            else if missing.contains(h) { n -= 60 }
            else if i.cached { n += 35 }
        } else { n -= 120 }

        // Large enough that the chosen resolution really comes first, before codec, sound and the order of add-ons.
        switch (quality, i.resolution) {
        case (.best, .uhd): n += 60
        case (.best, .p1080): n += 40
        case (.best, .p720): n += 16
        case (.balanced, .p1080): n += 50
        case (.balanced, .p720): n += 28
        case (.balanced, .uhd): n += 20
        case (.battery, .p720): n += 50
        case (.battery, .p1080): n += 32
        case (.battery, .p480): n += 24
        case (.battery, .uhd): n -= 20
        case (_, .p480): n += 2
        default: break
        }
        if i.hdr != nil, quality == .best { n += 5 }

        switch i.codec {
        case .hevc: n += 3   // hardware on every supported iPhone, and a smaller download
        case .avc: n += 2
        case .av1: n += hardwareAV1 ? 3 : -25
        case .vp9: n -= 6
        case .other: break
        }
        switch i.audio {
        case "Atmos", "DD+": n += 2
        case "AAC", "AC3": n += 1
        case "TrueHD", "DTS", "DTS-HD": n -= 3   // must be re-encoded on the device
        default: break
        }
        // A remux is 5 to 10 times the bytes for a difference a phone screen cannot show.
        if i.isRemux { n += quality == .best ? 3 : -8 }
        if quality != .best, let size = i.size, size > 12 * 1_073_741_824 { n -= 6 }
        if i.isTheaterRip { n -= 80 }
        if s.url == nil, let seeds = i.seeders { n += seeds == 0 ? -28 : Double(min(seeds / 10, 10)) }
        if let g = preferredBingeGroup, g == s.bingeGroup { n += 40 }
        n += Double(max(0, 12 - s.addonIndex * 4)) / 2
        return n
    }
}
