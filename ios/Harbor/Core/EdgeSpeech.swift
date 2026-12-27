import CryptoKit
import Foundation

struct EdgeVoice: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var locale: String
    var gender: String
    var language: String { String(locale.prefix { $0 != "-" }) }

    /// The voices the desktop always offers (narrationVoices in src/views/ebook/harbor-reader.tsx).
    static let standard: [EdgeVoice] = [
        ("en-US-AvaNeural", "Ava", "Female"), ("en-US-AndrewNeural", "Andrew", "Male"), ("en-US-AriaNeural", "Aria", "Female"),
        ("en-US-GuyNeural", "Guy", "Male"), ("en-US-JennyNeural", "Jenny", "Female"), ("en-GB-SoniaNeural", "Sonia", "Female"),
        ("en-GB-RyanNeural", "Ryan", "Male"), ("en-GB-LibbyNeural", "Libby", "Female"), ("en-AU-NatashaNeural", "Natasha", "Female"),
        ("en-AU-WilliamNeural", "William", "Male"), ("en-CA-ClaraNeural", "Clara", "Female"), ("en-CA-LiamNeural", "Liam", "Male"),
        ("ar-SA-ZariyahNeural", "زارية", "Female"), ("ar-SA-HamedNeural", "حامد", "Male"), ("ar-EG-SalmaNeural", "سلمى", "Female"),
        ("ar-EG-ShakirNeural", "شاكر", "Male"), ("ar-AE-FatimaNeural", "فاطمة", "Female"), ("ar-AE-HamdanNeural", "حمدان", "Male"),
        ("ar-KW-NouraNeural", "نورة", "Female"), ("ar-KW-FahedNeural", "فهد", "Male"),
    ].map { EdgeVoice(id: $0.0, name: $0.1, locale: String($0.0.prefix(5)), gender: $0.2) }
}

/// The voices of Microsoft Edge, spoken by the same service and in the same way as the desktop's
/// (src-tauri/src/ebook_tts.rs and the edge-tts-rust crate it uses).
actor EdgeSpeech {
    static let shared = EdgeSpeech()
    struct Word: Hashable, Sendable { var text: String; var at: Double }
    /// Finished speech on disk, with the second at which each piece of its text begins.
    struct Clip: Sendable { var file: URL; var starts: [Double]; var duration: Double }
    enum Failure: LocalizedError {
        case silent
        var errorDescription: String? { "Microsoft's voices did not answer." }
    }

    private static let host = "speech.platform.bing.com/consumer/speech/synthesize/readaloud"
    private static let client = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    private static let version = "2-143.0.3650.75"
    private static let agent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0"
    private static let separator = "\n\n"
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()
    /// A connection that can take the next text, so a group of texts wakes the radio once.
    private var idle: (socket: URLSessionWebSocketTask, since: Date)?
    /// Seconds between the phone's clock and Microsoft's; the token depends on the time.
    private var skew: TimeInterval = 0
    private var list: [EdgeVoice] = []
    private var pruned = false

    // MARK: Speech

    func clip(_ pieces: [String], voice: String) async throws -> Clip {
        let folder = Self.folder
        if !pruned { pruned = true; Self.prune(folder) }
        let name = SHA256.hash(data: Data((voice + "|" + pieces.joined(separator: Self.separator)).utf8)).map { String(format: "%02x", $0) }.joined()
        let audio = folder.appending(path: name + ".mp3"), times = folder.appending(path: name + ".json")
        if let d = try? Data(contentsOf: times), let starts = try? JSONDecoder().decode([Double].self, from: d), starts.count == pieces.count,
           let size = try? FileManager.default.attributesOfItem(atPath: audio.path)[.size] as? Int, size > 0 {
            return Clip(file: audio, starts: starts, duration: Self.seconds(size))
        }
        let (sound, words) = try await speak(pieces.joined(separator: Self.separator), voice: voice)
        let starts = Self.starts(pieces, words, duration: Self.seconds(sound.count))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try sound.write(to: audio, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try JSONEncoder().encode(starts).write(to: times, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return Clip(file: audio, starts: starts, duration: Self.seconds(sound.count))
    }

    func speak(_ text: String, voice: String) async throws -> (Data, [Word]) {
        if let old = idle {
            idle = nil
            if -old.since.timeIntervalSinceNow < 20, let r = try? await turn(old.socket, text, voice, patience: 4) { return r }
            old.socket.cancel()
            try Task.checkCancellation()
        }
        #if DEBUG
        let began = Date()
        #endif
        do { return try await turn(connect(), text, voice) } catch {
            #if DEBUG
            print("EDGE no answer after \(Date().timeIntervalSince(began)) s: \(error)")
            #endif
            try Task.checkCancellation()
            guard await correctClock() else { throw error }
            return try await turn(connect(), text, voice)
        }
    }

    private func connect() -> URLSessionWebSocketTask {
        let link = "wss://\(Self.host)/edge/v1?TrustedClientToken=\(Self.client)&ConnectionId=\(Self.id())&Sec-MS-GEC=\(token)&Sec-MS-GEC-Version=\(Self.version)"
        var r = URLRequest(url: URL(string: link)!, timeoutInterval: 15)
        for (k, v) in ["Origin": "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", "Pragma": "no-cache", "Cache-Control": "no-cache"] { r.setValue(v, forHTTPHeaderField: k) }
        identify(&r)
        let s = session.webSocketTask(with: r)
        s.resume()
        return s
    }
    private func identify(_ r: inout URLRequest) {
        r.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        r.setValue("muid=\(Self.id().uppercased());", forHTTPHeaderField: "Cookie")
    }

    /// One text and its answer. The connection is kept for the next text when all went well.
    private func turn(_ socket: URLSessionWebSocketTask, _ text: String, _ voice: String, patience: Double = 8) async throws -> (Data, [Word]) {
        // A socket that stays open without an answer reports nothing by itself. Long speech on a slow network is fine
        // as long as something arrives.
        func watch(_ seconds: Double) -> Task<Void, Error> { Task { try await Task.sleep(for: .seconds(seconds)); socket.cancel() } }
        return try await withTaskCancellationHandler {
            var watchdog = watch(patience)
            defer { watchdog.cancel() }
            let now = Self.timestamp()
            try await socket.send(.string("X-Timestamp:\(now)\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n"
                + #"{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":false,"wordBoundaryEnabled":true},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}"# + "\r\n"))
            try await socket.send(.string("X-RequestId:\(Self.id())\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:\(now)Z\r\nPath:ssml\r\n\r\n" + Self.ssml(text, voice: voice)))
            var sound = Data(), words: [Word] = []
            while true {
                let message = try await socket.receive()
                watchdog.cancel()
                watchdog = watch(8)
                switch message {
                case .data(let d): if let a = Self.audio(in: d) { sound.append(a) }
                case .string(let s):
                    if s.contains("Path:audio.metadata") { words += Self.words(in: s) }
                    if s.contains("Path:turn.end") {
                        guard !sound.isEmpty else { socket.cancel(); throw Failure.silent }
                        idle?.socket.cancel()
                        idle = (socket, Date())
                        return (sound, words)
                    }
                @unknown default: break
                }
            }
        } onCancel: { socket.cancel() }
    }

    static func ssml(_ text: String, voice: String) -> String {
        var safe = ""
        for u in text.unicodeScalars {
            switch u {
            case "&": safe += "&amp;"
            case "<": safe += "&lt;"
            case ">": safe += "&gt;"
            case "\"": safe += "&quot;"
            case "'": safe += "&apos;"
            case "\t", "\n", "\r": safe.unicodeScalars.append(u)
            default: if u.value < 32 { safe += " " } else { safe.unicodeScalars.append(u) }
            }
        }
        let name = voice.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'><voice name='\(name)'>"
            + "<prosody pitch='+0Hz' rate='+0%' volume='+0%'>\(safe)</prosody></voice></speak>"
    }
    /// Two bytes give the length of a header; sound follows it.
    static func audio(in d: Data) -> Data? {
        let b = [UInt8](d)
        guard b.count > 2 else { return nil }
        let end = 2 + Int(b[0]) * 256 + Int(b[1])
        guard end < b.count, let head = String(bytes: b[2..<end], encoding: .utf8), head.contains("Path:audio") else { return nil }
        let start = b[end...].starts(with: [13, 10]) ? end + 2 : end
        return start < b.count ? Data(b[start...]) : nil
    }
    static func words(in message: String) -> [Word] {
        struct Meta: Decodable {
            struct Row: Decodable { var type: String; var data: Info; enum CodingKeys: String, CodingKey { case type = "Type", data = "Data" } }
            struct Info: Decodable { var offset: Double?; var text: Label?; enum CodingKeys: String, CodingKey { case offset = "Offset", text } }
            struct Label: Decodable { var text: String; enum CodingKeys: String, CodingKey { case text = "Text" } }
            var metadata: [Row]
            enum CodingKeys: String, CodingKey { case metadata = "Metadata" }
        }
        guard let r = message.range(of: "\r\n\r\n"), let m = try? JSONDecoder().decode(Meta.self, from: Data(message[r.upperBound...].utf8)) else { return [] }
        return m.metadata.compactMap { row in
            guard row.type == "WordBoundary", let at = row.data.offset, let t = row.data.text?.text else { return nil }
            return Word(text: HTMLText.decode(t), at: at / 10_000_000)
        }
    }
    /// Second at which each piece starts, found by following the spoken words through the text.
    static func starts(_ pieces: [String], _ words: [Word], duration: Double) -> [Double] {
        let whole = pieces.joined(separator: separator) as NSString
        var begins: [Int] = [], at = 0
        for p in pieces { begins.append(at); at += (p as NSString).length + (separator as NSString).length }
        var out = [Double?](repeating: nil, count: pieces.count), cursor = 0, piece = 0
        for w in words {
            // A word that reads differently from what is written must not send the search far ahead.
            let hit = whole.range(of: w.text, options: .literal, range: NSRange(location: cursor, length: min(whole.length - cursor, 400)))
            guard hit.location != NSNotFound else { continue }
            cursor = hit.location + hit.length
            while piece + 1 < begins.count, hit.location >= begins[piece + 1] { piece += 1 }
            if out[piece] == nil { out[piece] = max(0, w.at - 0.05) }
        }
        out[0] = 0
        var next = duration
        return out.reversed().map { next = $0 ?? next; return next }.reversed()
    }
    private static func seconds(_ bytes: Int) -> Double { Double(bytes) * 8 / 48_000 }

    // MARK: Voices

    /// The desktop's default, and its first voice for Arabic books.
    static let standardVoice = ["en": "en-US-AvaNeural", "ar": "ar-SA-ZariyahNeural"]

    func voices() async -> [EdgeVoice] {
        if !list.isEmpty { return list }
        struct Kept: Codable { var at: Date; var voices: [EdgeVoice] }
        let kept = Files.load(Kept.self, "edge-voices.json")
        if let kept, -kept.at.timeIntervalSinceNow < 7 * 86_400 { list = kept.voices; return list }
        struct Row: Decodable { var ShortName: String; var Locale: String; var Gender: String }
        var r = voiceRequest()
        identify(&r)
        guard let (d, answer) = try? await session.data(for: r), (answer as? HTTPURLResponse)?.statusCode == 200,
              let rows = try? JSONDecoder().decode([Row].self, from: d), !rows.isEmpty else { return kept?.voices ?? EdgeVoice.standard }
        let known = Dictionary(uniqueKeysWithValues: EdgeVoice.standard.map { ($0.id, $0.name) })
        list = rows.map { v in
            let short = v.ShortName.replacingOccurrences(of: v.Locale + "-", with: "").replacingOccurrences(of: "MultilingualNeural", with: " Multilingual").replacingOccurrences(of: "Neural", with: "")
            return EdgeVoice(id: v.ShortName, name: known[v.ShortName] ?? short, locale: v.Locale, gender: v.Gender)
        }
        Files.save(Kept(at: Date(), voices: list), "edge-voices.json")
        return list
    }
    private func voiceRequest(timeout: Double = 15) -> URLRequest {
        URLRequest(url: URL(string: "https://\(Self.host)/voices/list?trustedclienttoken=\(Self.client)&Sec-MS-GEC=\(token)&Sec-MS-GEC-Version=\(Self.version)")!, timeoutInterval: timeout)
    }
    private func correctClock() async -> Bool {
        var r = voiceRequest(timeout: 4)
        identify(&r)
        guard let (_, answer) = try? await session.data(for: r), let date = (answer as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date") else { return false }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let server = f.date(from: date) else { return false }
        let off = server.timeIntervalSinceNow
        guard abs(off - skew) > 60 else { return false }
        skew = off
        return true
    }

    // MARK: Saved speech

    static let folder = URL.cachesDirectory.appending(path: "narration")
    nonisolated static func clear() { try? FileManager.default.removeItem(at: folder) }
    private static func prune(_ folder: URL) {
        let old = Date().addingTimeInterval(-30 * 86_400)
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < old { try? FileManager.default.removeItem(at: f) }
        }
    }

    // MARK: Token

    private static func id() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    private static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM dd yyyy HH:mm:ss"
        return f.string(from: Date()) + " GMT+0000 (Coordinated Universal Time)"
    }
    private var token: String {
        let seconds = UInt64(max(0, Date().timeIntervalSince1970 + skew)) + 11_644_473_600
        return Self.token(ticks: seconds / 300 * 300 * 10_000_000)
    }
    /// generate_sec_ms_gec_v2_from_ticks in the edge-tts-rust crate. The service refuses the older plain SHA-256 form.
    static func token(ticks: UInt64) -> String {
        let text = [UInt8]("\(ticks)\(client)".utf8)
        let digest = [UInt8](SHA256.hash(data: [UInt8]("Copyright (C) Microsoft Corporation. All rights reserved.".utf8) + text))
        func word(_ b: [UInt8], _ i: Int) -> UInt32 { b[i..<(i + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        func turn(_ v: UInt32) -> UInt32 { v << 16 | v >> 16 }
        let a = word(digest, 0) | 1, b = word(digest, 4) | 1
        let factors: [UInt32] = [a &* 0x8289_3933, b &* 0x8289_3933]
        let table: [(UInt32, UInt32)] = [
            (0xE82E_91B1, 0xB327_00D0), (0x44DE_24C6, 0x88DF_F51D), (0x3BEB_65BC, 0x2951_4038), (0xC89C_5933, 0xB328_CBDF),
            (0x8D1E_C211, 0xD405_B4D5), (0x314E_F5D5, 0x26E5_5F3C), (0xE924_91B1, 0x6078_01C6), (0xF0A5_B9D5, 0x82B2_C1FB),
            (0x0606_4CF3, 0xFA51_A3DA), (0xDA79_FA60, 0x207C_C464), (0xBED2_0560, 0x3C3C_74F3), (0x89F9_C9F8, 0xD2D1_4B61),
            (0x35FA_38C6, 0xBB04_A2C1), (0xCB49_E3C6, 0xC562_6167),
        ]
        var terms: [UInt32] = [], offsets: [UInt32] = []
        for (i, t) in table.enumerated() { terms.append(t.0 &* factors[i % 2]); offsets.append(t.1) }
        var bytes = [0] + text
        while bytes.count % 8 != 0 { bytes.append(0) }
        for i in 0..<(bytes.count / 4) {
            let w = word(bytes, i * 4), even = i % 2 == 0
            var term = w &* (even ? a : b)
            var offset = turn(w) &* (even ? 0xEF05_69FB : 0xC317_13DB)
            if i == 0 { term = term &+ 0xF2F9_0B1A &* factors[0]; offset = offset &+ 0x0B1A_0000 }
            terms.append(term)
            offsets.append(offset)
        }
        var sum: UInt32 = 0, last: UInt32 = 0, state: UInt32 = 0, total: UInt32 = 0
        for i in stride(from: 0, to: terms.count, by: 2) {
            var q = turn(offsets[i] &+ terms[i]) &* 0x76F5_0F34
            sum = sum &+ (turn(q) &* 0xC3EF_EA97 &+ q)
            q = turn(offsets[i + 1] &+ terms[i + 1]) &* 0x1881_CE3C
            last = turn(q) &* 0x35BD_1EC9 &+ q
            sum = sum &+ last
            state = state &* a &+ terms[i]
            for k: UInt32 in [0xCF98_B111, 0x8708_5B9F, 0x12CE_B96D, 0x257E_1D83] { state = turn(state) &* k }
            total = total &+ state
            var t = state &* b &+ terms[i + 1]
            for k: UInt32 in [0xA274_16F5, 0xD383_96FF, 0x7C93_2B89, 0xBFA4_9F69] { t = turn(t) &* k }
            state = t
            total = total &+ state
        }
        let sums = [last ^ state, sum ^ total].flatMap { v in (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined() }
        return hex(sums) + "-" + hex(digest)
    }
}
