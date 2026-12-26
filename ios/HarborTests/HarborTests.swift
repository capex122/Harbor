import XCTest
@testable import Harbor

private let epubBase64 = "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"
private let gzipBase64 = "H4sIAAAAAAAC/8tIzcnJV8gYJYkgAcFIQlksAQAA"

final class HarborTests: XCTestCase {
    private func stream(_ title: String, _ url: String = UUID().uuidString) -> StreamItem { StreamItem(title: title, url: "https://x/\(url)") }
    private func ranker(_ q: Quality) -> StreamRanker { StreamRanker(quality: q, canPlayTorrents: false, hardwareAV1: false) }

    // MARK: Sources

    func testReadsQualityFromNames() {
        let i = StreamInfo.parse(StreamItem(name: "4K", title: "Film.2024.2160p.WEB-DL.DV.HEVC 12.5 GB 👤 34"))
        XCTAssertEqual(i.resolution, .uhd)
        XCTAssertEqual(i.codec, .hevc)
        XCTAssertNotNil(i.hdr)
        XCTAssertEqual(i.seeders, 34)
        XCTAssertEqual(Double(i.size ?? 0) / 1e9, 12.5, accuracy: 1.5)
        XCTAssertEqual(StreamInfo.parse(stream("Film 1080p x264")).resolution, .p1080)
        XCTAssertTrue(StreamInfo.parse(stream("Film HDCAM 1080p")).isTheaterRip)
    }

    func testQualityChoiceDecidesTheFirstSource() {
        let all = [stream("Film 2160p HEVC 20 GB"), stream("Film 1080p HEVC 3 GB"), stream("Film 720p x264 1 GB")]
        XCTAssertEqual(ranker(.best).rank(all).first?.info.resolution, .uhd)
        XCTAssertEqual(ranker(.balanced).rank(all).first?.info.resolution, .p1080)
        XCTAssertEqual(ranker(.battery).rank(all).first?.info.resolution, .p720)
    }

    func testTheaterRipAndSoftwareAV1ComeAfterANormalSource() {
        let r = ranker(.balanced).rank([stream("Film HDCAM 1080p"), stream("Film 1080p AV1 2 GB"), stream("Film 1080p HEVC 2 GB")])
        XCTAssertEqual(r.first?.info.codec, .hevc)
        XCTAssertEqual(r.last?.info.isTheaterRip, true)
    }

    // MARK: Addons

    func testAddonLinks() {
        XCTAssertEqual(AddonClient.normalize("stremio://a.com/x/manifest.json"), "https://a.com/x/manifest.json")
        XCTAssertEqual(AddonClient.normalize("a.com/x"), "https://a.com/x/manifest.json")
        XCTAssertNil(AddonClient.normalize("  "))
        XCTAssertEqual(AddonClient.url("https://a.com/k%2Fv/manifest.json?t=1", "stream/movie/tt1.json")?.absoluteString,
                       "https://a.com/k%2Fv/stream/movie/tt1.json?t=1")
    }

    func testAddonAnswersOnlyForItsIds() throws {
        let json = #"{"id":"a","name":"A","types":["movie"],"resources":["catalog",{"name":"stream","types":["movie","series"],"idPrefixes":["tt"]}]}"#
        let a = Addon(transportUrl: "https://a/manifest.json", manifest: try JSONDecoder().decode(Manifest.self, from: Data(json.utf8)))
        XCTAssertTrue(a.accepts("stream", type: "series", id: "tt1:1:1"))
        XCTAssertFalse(a.accepts("stream", type: "series", id: "kitsu:1"))
        XCTAssertFalse(a.accepts("meta", type: "movie", id: "tt1"))
    }

    func testOneBrokenRowDoesNotLoseTheList() throws {
        let json = #"[{"id":"tt1","type":"movie","name":"A","year":2020},{"broken":true},7,{"id":"tt2","type":"movie","name":"B"}]"#
        let m = try JSONDecoder().decode(LossyArray<Meta>.self, from: Data(json.utf8)).values
        XCTAssertEqual(m.map(\.id), ["tt1", "tt2"])
        XCTAssertEqual(m[0].releaseInfo, "2020")
    }

    func testNextEpisode() {
        var m = Meta(id: "tt1", type: "series", name: "S")
        m.videos = [Video(id: "s", title: "", season: 0, episode: 1), Video(id: "b", title: "", season: 2, episode: 1),
                    Video(id: "a", title: "", season: 1, episode: 1),
                    Video(id: "c", title: "", season: 2, episode: 2, released: Date().addingTimeInterval(86_400))]
        XCTAssertEqual(m.nextVideo(after: "a")?.id, "b")
        XCTAssertNil(m.nextVideo(after: "b"), "an episode that has not aired must not start")
        XCTAssertNil(m.nextVideo(after: "c"), "a season must not roll into the specials")
    }

    // MARK: Library

    @MainActor func testResumeAndFinish() {
        let lib = Library(file: "test-\(UUID()).json")
        let m = Meta(id: "test", type: "movie", name: "M"), v = Video(id: "test", title: "M")
        lib.record(m, video: v, position: 600, duration: 6000, final: false)
        XCTAssertEqual(lib.resumePosition("test", videoId: "test"), 600)
        XCTAssertEqual(lib.continueWatching.count, 1)
        lib.record(m, video: v, position: 5700, duration: 6000, final: false)
        XCTAssertNil(lib.resumePosition("test", videoId: "test"))
        XCTAssertTrue(lib.continueWatching.isEmpty)
        XCTAssertEqual(lib.entries["test"]?.watched, ["test"])
    }

    func testPlayingNeverChangesWhatTheStremioLibraryHolds() {
        let e = LibraryEntry(id: "tt1", type: "movie", name: "M"), v = Video(id: "tt1", title: "M")
        let p = Progress(position: 60, duration: 6000, at: Date())
        let base: [String: Any] = ["_id": "tt1", "name": "M", "type": "movie", "removed": false, "temp": false,
                                   "state": ["watched": "bitfield", "timesWatched": 3]]
        let kept = StremioAccount.record(e, v, p, base: base, now: Date())
        XCTAssertEqual(kept["removed"] as? Bool, false)
        XCTAssertEqual(kept["temp"] as? Bool, false)
        let state = kept["state"] as? [String: Any]
        XCTAssertEqual(state?["watched"] as? String, "bitfield")
        XCTAssertEqual(state?["timesWatched"] as? Int, 3)
        XCTAssertEqual(state?["timeOffset"] as? Int, 60_000)
        let fresh = StremioAccount.record(e, v, p, base: nil, now: Date())
        XCTAssertEqual(fresh["removed"] as? Bool, true)
        XCTAssertEqual(fresh["temp"] as? Bool, true)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(fresh))
        XCTAssertEqual(StremioAccount.entry(fresh)?.progress["tt1"]?.position, 60)
    }

    // MARK: Live TV

    func testM3U() {
        let r = M3U.parse("""
        #EXTM3U url-tvg="http://g/x.xml.gz"
        #EXTINF:-1 tvg-id="a.uk" tvg-logo="http://l/a.png" group-title="News, UK",Channel, One
        #EXTVLCOPT:http-user-agent=Test
        http://s/1.m3u8
        #EXTINF:-1,##### SPORT #####
        http://s/0
        #EXTINF:-1,Two
        http://s/2.ts|Referer=http%3A%2F%2Fr
        """, base: "p")
        XCTAssertEqual(r.guide, "http://g/x.xml.gz")
        XCTAssertEqual(r.channels.map(\.name).first, "Channel, One")
        XCTAssertEqual(r.channels[0].group, "News, UK")
        XCTAssertEqual(r.channels[0].tvgId, "a.uk")
        XCTAssertEqual(r.channels[0].headers, ["User-Agent": "Test"])
        XCTAssertEqual(r.channels.last?.url, "http://s/2.ts")
        XCTAssertEqual(r.channels.last?.headers, ["Referer": "http://r"])
        XCTAssertEqual(r.channels.last?.group, "Other")
    }

    func testLargePlaylistIsFast() {
        let row = "#EXTINF:-1 tvg-id=\"c\" tvg-logo=\"http://l/c.png\" group-title=\"G\",Name\nhttp://s/1.m3u8\n"
        let text = "#EXTM3U\n" + String(repeating: row, count: 20_000)
        let t = Date()
        XCTAssertEqual(M3U.parse(text, base: "p").channels.count, 20_000)
        XCTAssertLessThan(Date().timeIntervalSince(t), 8)
    }

    func testGuide() {
        let now = ISODate.parse("2026-01-01T12:00:00Z")!
        let xml = """
        <tv><programme start="20260101113000 +0000" stop="20260101123000 +0000" channel="a"><title>News &amp; Weather</title></programme>
        <programme start="20260109113000 +0000" stop="20260109123000 +0000" channel="a"><title>Later</title></programme>
        <programme start="20260101113000 +0000" stop="20260101123000 +0000" channel="b"><title>Other</title></programme></tv>
        """
        let g = XMLTV.parse(Data(xml.utf8), channels: ["a"], now: now)
        XCTAssertEqual(g["a"]?.map(\.title), ["News & Weather"])
        XCTAssertNil(g["b"])
    }

    // MARK: Files

    func testGunzip() throws {
        XCTAssertEqual(try Inflate.gunzip(Data(base64Encoded: gzipBase64)!), Data(String(repeating: "hello ", count: 50).utf8))
        XCTAssertEqual(try Inflate.gunzip(Data("plain".utf8)), Data("plain".utf8))
    }

    func testEpubAndComicPages() throws {
        let data = Data(base64Encoded: epubBase64)!
        let file = URL.temporaryDirectory.appending(path: "test-\(UUID()).epub")
        try data.write(to: file)
        let b = try Epub.open(file)
        XCTAssertEqual(b.title, "Test Book")
        XCTAssertEqual(b.chapters.map(\.title), ["First", "Second"])
        XCTAssertTrue(try String(contentsOf: b.chapters[1].file, encoding: .utf8).contains("one one"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.root.deletingLastPathComponent().deletingLastPathComponent().appending(path: "escape.txt").path),
                       "a file in the archive must not land outside the book's folder")
        XCTAssertEqual(try ZipArchive(data: data).images.map(\.path), ["p2.jpg", "p10.jpg"])
        XCTAssertThrowsError(try ZipArchive(data: data.prefix(60)))
        XCTAssertThrowsError(try ZipArchive(data: Data(repeating: 0, count: 200)))
    }

    func testLanguages() {
        XCTAssertEqual(["eng", "ger", "pt-BR", "English", "ara", "fre"].map { Lang.code($0) }, ["en", "de", "pt", "en", "ar", "fr"])
    }

    // The example from the Subsonic API documentation.
    func testSubsonicToken() {
        let u = Subsonic(base: "http://s", user: "joe", password: "sesame").url("ping", salt: "c19b2d")
        XCTAssertTrue(u?.absoluteString.contains("t=26719a1196d2a940705a59634eb18eab") == true)
    }
}
