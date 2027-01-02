#if DEBUG
import AetherEngine
import SwiftUI

/// Plays real clips through the same controller and screen the user gets, and writes what happened to
/// Documents/smoke.json. Started by scripts/smoke.sh; not part of release builds.
@MainActor
enum Smoke {
    private static let env = ProcessInfo.processInfo.environment
    static var isRequested: Bool { env["HARBOR_SMOKE"] != nil }
    /// The book that scripts/photos.sh opens to photograph the reader while it reads aloud.
    static var demoBook: URL? { Files.list("Books", extensions: ["epub"]).first }
    /// A screen that is only reached by touch: "reader", "book", "manga-title" or "manga-reader".
    static let demo: String? = env["HARBOR_OPEN"].flatMap { ["reader", "book", "manga-title", "manga-reader", "manga-library", "songs", "sources"].contains($0) ? $0 : nil }
    static var panel: String? { env["HARBOR_PANEL"].flatMap { $0.isEmpty ? nil : $0 } }
    static var mode: String? { env["HARBOR_MODE"].flatMap { $0.isEmpty ? nil : $0 } }
    private static let player = PlayerController.shared
    private static var results: [[String: Any]] = []

    /// Fills a demo account that answers without a network, to photograph what only a signed-in user sees:
    /// "home", "picker", "editor" or "pin".
    static let account: String? = env["HARBOR_ACCOUNT"].flatMap { $0.isEmpty ? nil : $0 }
    static func signInDemo() async {
        let now = HarborSync.now
        func profile(_ id: String, _ name: String, _ avatar: String, _ color: String, _ more: [String: Any] = [:]) -> [String: Any] {
            ["syncId": id, "name": name, "avatar": avatar, "color": color, "isPrimary": id == "d1", "settingsLinked": true, "createdAt": now, "updatedAt": now].merging(more) { $1 }
        }
        func track(_ id: Int, _ title: String, _ artist: String) -> [String: Any] {
            ["id": "deezer:track:\(id)", "connectorId": "catalog", "sourceId": "\(id)", "title": title, "artist": artist, "artwork": "", "durationSeconds": 200, "durationLabel": "3:20", "explicit": false, "mediaKind": "audio"]
        }
        let songs = [track(3135556, "Harder, Better, Faster, Stronger", "Daft Punk"), track(1109731, "Lose Yourself", "Eminem"), track(3135553, "One More Time", "Daft Punk")]
        func item(_ id: String, _ name: String) -> [String: Any] { ["id": id, "type": "manga", "name": name, "addedAt": now] }
        let docs: [String: [String: Any]] = [
            "account:profiles": ["profiles": [profile("d1", "Alex", "/avatars/harbor_person_05.webp", "#7dd3fc"), profile("d2", "Sam", "/avatars/harbor_cat_02.webp", "#f472b6"),
                                              profile("d3", "Robin", "/avatars/harbor_space_01.webp", "#a3e635"),
                                              profile("d4", "Junior", "/kids/avatars/kid-2.webp", "#fbbf24", ["kid": ["age": 7, "curfewMinutes": 60]])]],
            "d1:mangafav": ["v": 1, "items": [
                "b:bm1": ["b": ["id": "bm1", "mangaId": "m1", "title": "The Lighthouse", "sourceId": "demo", "chapterId": "c4", "chapterLabel": "Chapter 4", "page": 12, "totalPages": 24, "name": "The storm begins", "createdAt": now]],
                "b:bm2": ["b": ["id": "bm2", "mangaId": "m2", "title": "Paper Boats", "sourceId": "demo", "chapterId": "c1", "chapterLabel": "Chapter 1", "page": 3, "totalPages": 18, "name": "Chapter 1 · p3", "createdAt": now - 9e7]],
            ]],
            "d1:mangalists": ["v": 1, "items": [
                "l1": ["id": "l1", "name": "Read next", "description": "For the long train ride", "createdAt": now, "updatedAt": now, "items": [item("m1", "The Lighthouse"), item("m2", "Paper Boats"), item("m3", "Night Ferry")]],
                "l2": ["id": "l2", "name": "Finished", "createdAt": now, "updatedAt": now - 1, "items": [item("m3", "Night Ferry")]],
            ]],
            "d1:music": ["v": 1, "items": [
                "like:deezer:track:3135556": ["like": songs[0]], "like:deezer:track:1109731": ["like": songs[1]],
                "list:p1": ["name": "Evening", "tracks": songs], "history": ["history": songs],
            ]],
        ]
        HarborAccount.stub = { _, path, body, _ in
            if path.hasSuffix("/login") || path.hasSuffix("/refresh") { return (200, ["token": "t", "refresh": "r", "user": ["username": "demo"]]) }
            if path.contains("/state") { return (200, ["rev": 9, "docs": docs.map { ["key": $0.key, "rev": 9, "value": $0.value] as [String: Any] }]) }
            if path.contains("/push"), let k = ((body?["writes"] as? [[String: Any]])?.first)?["key"] { return (200, ["results": [["key": k, "ok": true, "rev": 10] as [String: Any]]]) }
            return (404, [:])
        }
        try? await HarborAccount.shared.signIn(username: "demo", password: "demo")
        ProfileLock.set("1234", .profile, "d2")
        await HarborSync.shared.sync(force: true)
        if account != "home" { ProfileGate.shared.open() }
    }
    /// What add-ons really send: sources in every resolution among messages, a rating and torrents.
    static func demoSources() {
        func direct(_ title: String, _ gb: Int) -> StreamItem { var s = StreamItem(title: title, url: "http://127.0.0.1/\(title)"); s.videoSize = gb * 1_073_741_824; s.addonName = "Direct"; return s }
        func note(_ title: String, _ addon: String) -> StreamItem { var s = StreamItem(title: title, url: "http://127.0.0.1/\(title.count)"); s.addonName = addon; return s }
        var rating = StreamItem(title: "\u{274C} Episode: Rating not available\n\u{1F4FA} Series: 7.5/10 (105 votes)")
        rating.externalUrl = "https://example.com"
        rating.addonName = "Ratings"
        let torrent = StreamItem(title: "Show.S01E01.2160p.WEB-DL.HEVC.mkv", infoHash: String(repeating: "a", count: 40))
        AddonClient.stub = [
            .init(addon: "Status", items: [note("\u{2139}\u{FE0F} Sync debrid account library now. Select this stream, then retry this title in a few seconds.", "Status"), rating,
                                           note("Non-debrid searches disabled, use a debrid provider or another instance", "Status")]),
            .init(addon: "Direct", items: [direct("Show.S01E01.720p.WEB-DL.H.264.AAC.mkv", 1), direct("Show.S01E01.1080p.WEB-DL.HEVC.DDP5.1.mkv", 3), direct("Show.S01E01.2160p.WEB-DL.DV.HEVC.Atmos.mkv", 12)]),
            .init(addon: "Torrents", items: [torrent]), .init(addon: "Slow add-on", items: [], didAnswer: false),
        ]
        AppSettings.shared.quality = .best
    }
    static func demoNotes(_ f: URL) async {
        guard let b = try? await BookTarget.file(f, nil).resolve(), let c = try? await b.load().first else { return }
        func note(_ id: String, _ line: Int, _ start: Int, _ end: Int, _ text: String, _ color: Int, _ title: String = "", _ body: String = "", tags: [String] = [], reference: Bool = false) {
            BookNotes.shared.put(BookNote(id: id, chapterId: c.id, chapterLabel: c.title, volumeLabel: "Chapters", ranges: [.init(line: line, start: start, end: end)], text: text, color: BookNote.inks[color],
                                          density: 58, title: title, body: body, tags: tags, reference: reference, createdAt: Double(line)), in: b.id)
        }
        note("an1", 1, 4, 37, "harbor was quiet before sunrise, ", 0, "How it opens", "The quiet at the start comes back at the end.", tags: ["opening"])
        note("an2", 2, 0, 4, "Mara", 5, reference: true)
        note("an3", 3, 9, 37, "a single light moved along t", 3)
    }

    struct Failed: Error { var message: String }
    private static func check(_ ok: Bool, _ message: String) throws { if !ok { throw Failed(message: message) } }

    private static func wait(_ what: String, _ seconds: Double = 25, _ test: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !test() {
            if let f = player.failure { throw Failed(message: "\(what): player reported \(f)") }
            if Date() > end { throw Failed(message: "\(what): not reached in \(Int(seconds)) s (phase \(player.phase), time \(time))") }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    private static var time: Double { player.engine?.currentTime ?? 0 }

    /// Asks the script on the Mac for a screenshot and waits until it is taken. That can take many seconds, so the
    /// clip is paused meanwhile and does not play to its end.
    private static func shot(_ name: String) async {
        let resume = player.phase == .playing
        if resume { player.toggle() }
        let f = URL.documentsDirectory.appending(path: "shot")
        try? Data(name.utf8).write(to: f)
        for _ in 0..<400 where FileManager.default.fileExists(atPath: f.path) { try? await Task.sleep(for: .milliseconds(100)) }
        guard resume else { return }
        player.toggle()
        for _ in 0..<50 where player.phase != .playing { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func request(_ base: String, _ file: String, id: String) -> PlayRequest {
        var r = PlayRequest(title: file, url: URL(string: "\(base)/\(file)")!)
        r.meta = Meta(id: "smoke-\(id)", type: "movie", name: file)
        r.video = Video(id: "smoke-\(id)", title: file)
        return r
    }

    private static func run(_ name: String, _ body: () async throws -> [String: Any]) async {
        let began = Date()
        var row: [String: Any] = ["name": name]
        do { row.merge(try await body()) { $1 }; row["ok"] = true }
        catch let e as Failed { row["ok"] = false; row["error"] = e.message }
        catch { row["ok"] = false; row["error"] = "\(error)" }
        row["seconds"] = (Date().timeIntervalSince(began) * 10).rounded() / 10
        if let e = player.engine {
            row["route"] = "\(e.videoRoute)"
            row["audio"] = "\(e.audioDelivery)"
            row["size"] = "\(e.sourceVideoWidth)x\(e.sourceVideoHeight)"
        }
        results.append(row)
        log("SMOKE \(row)")
        player.close()
        try? await Task.sleep(for: .milliseconds(700))
    }

    /// Asks scripts/smoke.sh to record what the app is waiting for whenever the main thread stops answering.
    private nonisolated static func watchMainThread() {
        Thread.detachNewThread {
            let file = URL.documentsDirectory.appending(path: "hang")
            while true {
                let answer = DispatchSemaphore(value: 0), began = Date()
                DispatchQueue.main.async { answer.signal() }
                if answer.wait(timeout: .now() + 4) == .timedOut {
                    log("HANG began")
                    try? Data().write(to: file)
                    answer.wait()
                    log("HANG ended after \(Date().timeIntervalSince(began)) s")
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }
    private nonisolated static func log(_ line: String) {
        fputs("\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(line)\n", stderr)
    }

    /// Waits for moving video and returns how long the first picture took. The limit is generous because the first
    /// video after an install takes long on a virtual Mac; the result shows the real time.
    @discardableResult
    private static func started(_ seconds: Double = 2) async throws -> Double {
        let began = Date()
        try await wait("first picture", 240) { player.hasPicture }
        let first = (Date().timeIntervalSince(began) * 10).rounded() / 10
        try await wait("playing") { player.phase == .playing }
        let t = time
        try await wait("time advances") { time >= t + seconds }
        try check(player.engine?.audioDelivery != .droppedNoPipeline, "the sound was dropped")
        return first
    }

    /// The route an iPhone takes for H.264 and HEVC. Virtual Macs have no hardware decoder, so the engine picks
    /// software there unless scripts/setup.sh prepared a test build and HARBOR_ROUTE is "native".
    private static func checkRoute() throws {
        guard env["HARBOR_ROUTE"] == "native" else { return }
        let r = player.engine?.videoRoute
        try check(r == .loopback, "expected the hardware route, got \(r.map { "\($0)" } ?? "none")")
    }

    static func run() async {
        guard let base = env["HARBOR_SMOKE"] else { return }
        EngineLog.handler = { log($0) }
        watchMainThread()
        AppSettings.shared.subtitleLanguage = "en"
        AppSettings.shared.subtitlesOn = true
        AppSettings.shared.autoplayNext = false

        await run("mkv-h264 play pause seek subtitles") {
            player.play(request(base, "h264.mkv", id: "mkv"))
            let first = try await started()
            try checkRoute()
            try check(player.duration > 50, "wrong length \(player.duration)")
            try check(player.audioTracks.count == 2, "\(player.audioTracks.count) audio tracks")
            try check(player.subtitleTracks.count == 1, "\(player.subtitleTracks.count) subtitle tracks")
            try await wait("subtitle chosen") { player.activeSubtitle != nil }
            try await wait("subtitle lines") { player.engine?.subtitleCues.isEmpty == false }
            await shot("player-mkv")
            player.toggle()
            try await wait("paused") { player.phase == .paused }
            let p = time
            try? await Task.sleep(for: .seconds(1.5))
            try check(abs(time - p) < 0.3, "time moved while paused")
            try check(!UIApplication.shared.isIdleTimerDisabled, "the screen is kept awake while paused")
            let idle = await cpu(3)
            player.toggle()
            try await wait("resumed") { player.phase == .playing && time > p + 0.5 }
            player.seek(to: 40)
            try await wait("seek") { player.phase == .playing && time > 40.5 && time < 50 }
            if let other = player.audioTracks.first(where: { $0.id != player.activeAudio }) {
                player.selectAudio(other)
                try await wait("audio switch") { player.activeAudio == other.id && player.phase == .playing }
                let t = time
                try await wait("time advances after audio switch") { time > t + 1 }
            }
            await shot("player-seeked")
            return ["firstPicture": first, "cpuPaused": idle, "cpuPlaying": await cpu(3)]
        }
        await run("track list stays open while choosing") {
            player.play(request(base, "h264.mkv", id: "panel"))
            try await started()
            PlayerView.openTracks?()
            // Longer than the four seconds after which the controls hide.
            try? await Task.sleep(for: .seconds(6))
            try check(PlayerView.isPanelOpen, "the list closed by itself")
            player.selectSubtitle(nil)
            if let other = player.audioTracks.first(where: { $0.id != player.activeAudio }) { player.selectAudio(other) }
            let t = time
            try await wait("time advances") { time > t + 5 }
            try check(PlayerView.isPanelOpen, "the list closed after a choice")
            await shot("player-tracks")
            return [:]
        }
        await run("resume where it stopped") {
            guard let at = Library.shared.resumePosition("smoke-mkv", videoId: "smoke-mkv") else { throw Failed(message: "no position was saved") }
            try check(at > 38, "saved \(at)")
            var r = request(base, "h264.mkv", id: "mkv")
            r.startAt = at
            player.play(r)
            try await wait("first picture") { player.hasPicture }
            try await wait("playing") { player.phase == .playing }
            try check(time > at - 6, "started at \(time), not \(at)")
            return ["savedAt": at]
        }
        await run("mp4-hevc") { player.play(request(base, "hevc.mp4", id: "hevc")); let t = try await started(); try checkRoute(); await shot("player-hevc"); return ["firstPicture": t] }
        await run("webm-vp9") { player.play(request(base, "vp9.webm", id: "vp9")); let t = try await started(); await shot("player-vp9"); return ["firstPicture": t] }
        await run("hls") { player.play(request(base, "hls/index.m3u8", id: "hls")); try await started(); return [:] }
        await run("mpegts as live channel") {
            var r = PlayRequest(title: "Channel", url: URL(string: "\(base)/live.ts")!)
            r.isLive = true
            player.play(r)
            try await started()
            return [:]
        }
        await run("broken source falls back to the next one") {
            var r = request(base, "missing.mkv", id: "fallback")
            var good = StreamItem(title: "1080p", url: "\(base)/h264.mkv")
            good.addonName = "Test"
            r.alternatives = StreamRanker(quality: .balanced).rank([good])
            player.play(r)
            try await started()
            try check(player.request?.url.lastPathComponent == "h264.mkv", "still on \(player.request?.url.lastPathComponent ?? "")")
            return [:]
        }
        await run("unplayable source shows an error") {
            player.play(request(base, "missing.mkv", id: "missing"))
            let end = Date().addingTimeInterval(30)
            while player.failure == nil, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
            try check(player.failure != nil, "no error was shown")
            await shot("player-error")
            return [:]
        }
        await run("quick source changes") {
            for f in ["h264.mkv", "hevc.mp4", "h264.mkv"] { player.play(request(base, f, id: "quick")); try? await Task.sleep(for: .milliseconds(250)) }
            try await started()
            try check(player.duration > 50, "the wrong clip is playing")
            return [:]
        }
        await run("closed player is idle") {
            try? await Task.sleep(for: .seconds(2))
            let c = await cpu(5)
            try check(c < 8, "the closed player still uses \(c)% of a core")
            return ["cpuIdle": c]
        }
        let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: URL.documentsDirectory.appending(path: "smoke.json"), options: .atomic)
    }

    /// Processor use of the whole app in percent of one core.
    private static func cpu(_ seconds: Double) async -> Double {
        func used() -> Double {
            var u = rusage()
            getrusage(RUSAGE_SELF, &u)
            return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        }
        let a = used(), t = Date()
        try? await Task.sleep(for: .seconds(seconds))
        return ((used() - a) / Date().timeIntervalSince(t) * 1000).rounded() / 10
    }
}

/// The screens behind Smoke.demo.
struct DemoScreen: View {
    init() { if Smoke.demo == "sources" { Smoke.demoSources() } }
    @State private var ref: MangaRef?
    @State private var book: Book?
    @State private var error: String?
    @State private var isReady = false
    var body: some View {
        Group {
            switch Smoke.demo {
            case "reader": if let f = Smoke.demoBook, isReady { BookReader(target: .file(f, nil), listen: Smoke.mode == nil, panel: Smoke.panel.flatMap(BookReader.Panel.init)) }
            case "book": if let book { NavigationStack { BookView(book: book) } }
            case "manga-library": NavigationStack { MangaLibraryView(part: Smoke.panel == "lists" ? .lists : .marks) }
            case "sources": SourcesView(meta: Meta(id: "tt1", type: "series", name: "Show"), video: Video(id: "tt1:1:1", title: "Pilot", season: 1, episode: 1))
            case "songs": NavigationStack { SongsView(part: .likes) }
            case "manga-title": if let ref { NavigationStack { MangaView(source: ref.source, manga: ref.manga) } }
            default:
                if let ref {
                    MangaReader(title: ref.manga.title, chapters: [.init(id: "1", title: "Chapter 1"), .init(id: "2", title: "Chapter 2")], index: 0, start: 0, load: { _ in
                        guard let c = try await ref.source.chapters(ref.manga).last else { return [] }
                        return try await ref.source.pages(c).enumerated().map { ComicPage(id: $0.offset, source: .remote($0.element.url, $0.element.headers)) }
                    }, turned: { _, _, _ in }, panel: Smoke.panel.flatMap(MangaReader.Panel.init))
                }
            }
        }
        .overlay { if let error { Text(error) } }
        .task {
            if Smoke.demo == "reader", Smoke.panel == "notes" || Smoke.mode == "notes", let f = Smoke.demoBook { await Smoke.demoNotes(f) }
            isReady = true
            ReaderPrefs.shared.book.mode = Smoke.mode.flatMap(BookPrefs.Mode.init) ?? .harbor
            ReaderPrefs.shared.manga.mode = Smoke.mode.flatMap(MangaPrefs.Mode.init) ?? .long
            do {
                if Smoke.demo == "book" { book = try await Gutendex.books().books.first }
                if Smoke.demo?.hasPrefix("manga") == true, Smoke.demo != "manga-library", let s = try await Suwayomi.saved?.sources().first, let m = try await s.browse(search: "", page: 1).items.first { ref = MangaRef(s, m) }
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
