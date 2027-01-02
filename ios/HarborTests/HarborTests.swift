import AVFoundation
import SwiftUI
import WebKit
import XCTest
@testable import Harbor

private let epubBase64 = "UEsDBBQAAAAAAOeTml1vYassFAAAABQAAAAIAAAAbWltZXR5cGVhcHBsaWNhdGlvbi9lcHViK3ppcFBLAwQUAAAACADnk5pdK5XZwXcAAAChAAAAFgAAAE1FVEEtSU5GL2NvbnRhaW5lci54bWxNjMEKAiEQQH9l8d5a10FdCDq30BeYjSTpjDga+/lBh63bO7z3zLKVPL2xSWKy6jQf1eJMYOo+EbZpK5nEqtEI2EsSIF9QoAfgivTgMApSh68Ge6acacw9pozywymOnA/V96dV18t5vek782vmGpV2Rv8Vej+5D1BLAwQUAAAACADnk5pd99yJ988AAABpAQAADgAAAE9FQlBTL2Jvb2sub3BmbdBNasMwEAXgqwhBtxo7m4KRFegZcgFZGsUi+kOa1jp+idM6KXQ78703MPLcY2BfWJvPaeajGPhZyaLNTV+R9RhSm/lKVCaAbduEt8WJXK9wGoZ3yMXxB5qsOVz5rGE31gAGjJiowShG4EpGJG01aSWtmchTQHXBRuwj55uEYybhCaNO3mEjJT1hZN7OXHO2VnQzJ+wEOaHoK8XA4cUsfwxt+e00LP+4dLhsRDL9voTnzVZ8QkbZ3OUjVtExb/fM8lv1MtN7w55TEn5eqb4BUEsDBBQAAAAIAOeTml3SrUsabQAAANkAAAANAAAAT0VCUFMvdG9jLm5jeLPJS66ws8lLLPNNLADTAfmZeSVglk9iUmqOnU1JakWJnVtmUXGJjT6YbaOPkEzOzytJzStRKC5KtlUCyeqXlOerGhkk6VVklOTmKFco6UPUI4zFbkFwanJ+XgpRNuTnpUJMRzMbxAT7Qh/kJwBQSwMEFAAAAAgA55OaXUJj6WwrAAAA0QQAABQAAABPRUJQUy90ZXh0L29uZS54aHRtbLPJKMnNsbNJyk+ptLMpsMvPS1UYxaN4FI/i/CGAbfQL7Gz0IaWXPrgoAwBQSwMEFAAAAAgA55OaXfWbuLoeAAAAJAAAABYAAABPRUJQUy90ZXh0L3R3byBiLnhodG1ss8koyc2xs0nKT6m0symwKynPt9EvsLPRhwjog2UBUEsDBBQAAAAIAOeTml0fKKpnBAAAAAIAAAAQAAAALi4vLi4vZXNjYXBlLnR4dMvLBwBQSwMEFAAAAAgA55OaXYMW3IwDAAAAAQAAAAcAAABwMTAuanBnqwAAUEsDBBQAAAAIAOeTml2DFtyMAwAAAAEAAAAGAAAAcDIuanBnqwAAUEsBAhQAFAAAAAAA55OaXW9hqywUAAAAFAAAAAgAAAAAAAAAAAAAAIABAAAAAG1pbWV0eXBlUEsBAhQAFAAAAAgA55OaXSuV2cF3AAAAoQAAABYAAAAAAAAAAAAAAIABOgAAAE1FVEEtSU5GL2NvbnRhaW5lci54bWxQSwECFAAUAAAACADnk5pd99yJ988AAABpAQAADgAAAAAAAAAAAAAAgAHlAAAAT0VCUFMvYm9vay5vcGZQSwECFAAUAAAACADnk5pd0q1LGm0AAADZAAAADQAAAAAAAAAAAAAAgAHgAQAAT0VCUFMvdG9jLm5jeFBLAQIUABQAAAAIAOeTml1CY+lsKwAAANEEAAAUAAAAAAAAAAAAAACAAXgCAABPRUJQUy90ZXh0L29uZS54aHRtbFBLAQIUABQAAAAIAOeTml31m7i6HgAAACQAAAAWAAAAAAAAAAAAAACAAdUCAABPRUJQUy90ZXh0L3R3byBiLnhodG1sUEsBAhQAFAAAAAgA55OaXR8oqmcEAAAAAgAAABAAAAAAAAAAAAAAAIABJwMAAC4uLy4uL2VzY2FwZS50eHRQSwECFAAUAAAACADnk5pdgxbcjAMAAAABAAAABwAAAAAAAAAAAAAAgAFZAwAAcDEwLmpwZ1BLAQIUABQAAAAIAOeTml2DFtyMAwAAAAEAAAAGAAAAAAAAAAAAAACAAYEDAABwMi5qcGdQSwUGAAAAAAkACQAeAgAAqAMAAAAA"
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

    func testAddonMessagesAreNotSources() {
        func item(_ text: String, size: Int? = nil) -> StreamItem { var s = stream(text); s.videoSize = size; return s }
        var rating = StreamItem(title: "\u{274C} Episode: Rating not available\n\u{1F4FA} Series: 7.5/10 (105 votes)")
        rating.externalUrl = "https://example.com"
        let messages = [item("\u{2139}\u{FE0F} Sync debrid account library now. Select this stream, then retry this title in a few seconds."),
                        item("Non-debrid searches disabled on ElfHosted, use a debrid provider or another instance"), rating]
        for m in messages { XCTAssertTrue(StreamInfo.parse(m).isNotice, m.title ?? "") }
        for real in [item("Server 1"), item("Show S01E01 720p"), item("\u{274C} Not Ready Film.2160p.mkv"), item("The Error", size: 2_000_000_000), StreamItem(title: "Disabled", infoHash: "aa")] {
            XCTAssertFalse(StreamInfo.parse(real).isNotice, real.title ?? "")
        }
        for q in Quality.allCases {
            let r = ranker(q).rank(messages + [stream("Film 480p")])
            XCTAssertEqual(r.count, 4)
            XCTAssertEqual(r.first?.info.resolution, .p480, "a message must never be the best match")
        }
    }

    func testEveryQualityChoiceKeepsEveryResolution() {
        let all = [stream("\u{26A1} Film 720p cached"), stream("Film 1080p TrueHD REMUX"), stream("Film 2160p DTS-HD REMUX HEVC"), stream("Film \u{1D7F0}\u{1D5DE} HEVC")]
        for q in Quality.allCases { XCTAssertEqual(ranker(q).rank(all).count, 4) }
        XCTAssertEqual(ranker(.best).rank(all).prefix(2).map(\.info.resolution), [.uhd, .uhd], "a link that calls itself cached must not push 4K down")
        XCTAssertEqual(ranker(.best).rank(all).last?.info.resolution, .p720)
    }

    func testTorrentsOfADebridService() {
        var r = ranker(.best)
        let sharp = StreamItem(title: "Film 2160p HEVC", infoHash: "aa"), gone = StreamItem(title: "Film 2160p HEVC HDR", infoHash: "bb")
        XCTAssertEqual(r.rank([sharp, stream("Film 720p")]).first?.info.resolution, .p720)
        r.canPlayTorrents = true
        r.ready = ["aa": .torBox]
        r.missing = ["bb"]
        let list = r.rank([gone, stream("Film 1080p"), sharp])
        XCTAssertEqual(list.map(\.item.infoHash), ["aa", nil, "bb"])
        XCTAssertEqual(list.first?.readyAt, .torBox)
    }

    func testPatienceWithAIOStreams() throws {
        func addon(_ name: String) throws -> Addon { Addon(transportUrl: "https://a/manifest.json", manifest: try JSONDecoder().decode(Manifest.self, from: Data(#"{"id":"a","name":"\#(name)","version":"1"}"#.utf8))) }
        XCTAssertEqual(AddonClient.patience(try addon("AIOStreams | X")), 60)
        XCTAssertEqual(AddonClient.patience(try addon("Comet")), 25)
    }

    func testFileOfATorrent() {
        func f(_ n: String, _ s: Int64) -> Debrid.File { .init(name: n, size: s, ref: n) }
        let pack = [f("/Show/Show.S01E01.mkv", 5), f("/Show/Show.S01E02.mkv", 4), f("/Show/Show.S01E12.mkv", 9), f("/Show/info.nfo", 1)]
        XCTAssertEqual(Debrid.pick(pack, .init(season: 1, episode: 2), ordered: true)?.size, 4)
        XCTAssertEqual(Debrid.pick(pack, .init(file: "show.s01e12.mkv", season: 1, episode: 2), ordered: true)?.size, 9)
        XCTAssertNil(Debrid.pick(pack, .init(season: 2, episode: 2), ordered: true), "the wrong episode must not start")
        XCTAssertEqual(Debrid.pick([f("Anime - 13.mkv", 1), f("Anime - 14.mkv", 2)], .init(index: 1, season: 2, episode: 1), ordered: true)?.size, 2)
        XCTAssertEqual(Debrid.pick([f("Film.mkv", 50), f("Film-sample.mkv", 90), f("extra.mp4", 2)], .init(), ordered: true)?.name, "Film.mkv")
        XCTAssertNil(Debrid.pick([f("a.rar", 1)], .init(), ordered: true))
    }

    func testDebridLinks() async throws {
        // What each service answers, by the end of the address.
        func client(_ s: Debrid.Service, _ answers: [(String, String)]) -> Debrid {
            Debrid(service: s, key: "k", pause: .milliseconds(1)) { r in
                let path = r.url?.path() ?? ""
                XCTAssertTrue(s == .premiumize ? r.url?.query()?.contains("apikey=k") == true : r.value(forHTTPHeaderField: "Authorization") == "Bearer k")
                guard let a = answers.first(where: { path.hasSuffix($0.0) }) else { return (404, Data()) }
                return (200, Data(a.1.utf8))
            }
        }
        let want = Debrid.Want(season: 1, episode: 2), hash = String(repeating: "a", count: 40)
        var step = 0
        let rd = Debrid(service: .realDebrid, key: "k", pause: .milliseconds(1)) { r in
            let path = r.url?.path() ?? ""
            if path.hasSuffix("addMagnet") { return (201, Data(#"{"id":"R"}"#.utf8)) }
            if path.hasSuffix("selectFiles/R") { XCTAssertEqual(r.httpBody.map { String(decoding: $0, as: UTF8.self) }, "files=8"); step = 1; return (204, Data()) }
            if path.hasSuffix("unrestrict/link") { return (200, Data(#"{"download":"https://x/rd"}"#.utf8)) }
            let chosen = step
            return (200, Data(#"{"status":"\#(chosen == 0 ? "waiting_files_selection" : "downloaded")","links":["https://h/1"],"files":[{"id":7,"path":"/S01E01.mkv","bytes":1,"selected":0},{"id":8,"path":"/S01E02.mkv","bytes":1,"selected":\#(chosen)}]}"#.utf8))
        }
        var links = [try await rd.link(hash, want).absoluteString]
        links.append(try await client(.torBox, [("createtorrent", #"{"success":true,"data":{"torrent_id":5}}"#), ("requestdl", #"{"success":true,"data":"https://x/tb"}"#),
                                                ("mylist", #"{"success":true,"data":{"download_finished":true,"files":[{"id":0,"name":"a/S01E02.mkv","size":1}]}}"#)]).link(hash, want).absoluteString)
        links.append(try await client(.allDebrid, [("upload", #"{"status":"success","data":{"magnets":[{"id":3}]}}"#), ("magnet/status", #"{"status":"success","data":{"magnets":{"id":3,"statusCode":4}}}"#),
                                                   ("files", #"{"status":"success","data":{"magnets":[{"id":"3","files":[{"n":"a","e":[{"n":"S01E02.mkv","s":1,"l":"https://h/2"}]}]}]}}"#),
                                                   ("unlock", #"{"status":"success","data":{"link":"https://x/ad"}}"#)]).link(hash, want).absoluteString)
        links.append(try await client(.premiumize, [("directdl", #"{"status":"success","content":[{"path":"a/S01E02.mkv","size":"1","link":"https://x/pm"}]}"#)]).link(hash, want).absoluteString)
        links.append(try await client(.debridLink, [("add", #"{"success":true,"value":{"id":"z"}}"#), ("list", #"{"success":true,"value":[{"id":"z","status":6,"files":[{"name":"S01E02.mkv","size":1,"downloadUrl":"https://x/dl"}]}]}"#)]).link(hash, want).absoluteString)
        XCTAssertEqual(links, ["rd", "tb", "ad", "pm", "dl"].map { "https://x/\($0)" })

        let have = await client(.torBox, [("checkcached", #"{"success":true,"data":{"\#(hash)":{"name":"x"}}}"#)]).ready([hash, "bb"])
        XCTAssertEqual(have.have, [hash])
        XCTAssertTrue(have.isComplete)
        let down = await client(.premiumize, []).ready([hash])
        XCTAssertFalse(down.isComplete, "no answer does not mean that the torrent is missing")
        do {
            _ = try await Debrid(service: .torBox, key: "k", send: { _ in (403, Data(#"{"success":false,"error":"BAD_TOKEN","detail":"x"}"#.utf8)) }).link(hash, want)
            XCTFail("a refused key must be reported")
        } catch let e as Debrid.Failure { XCTAssertTrue(e.message.contains("did not accept your key")) }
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
        XCTAssertTrue(try String(contentsOf: b.file(b.chapters[1]), encoding: .utf8).contains("one one"))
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

    // MARK: Manga and eBook sources, through the desktop's own code

    private func useFixtures() {
        let bundle = Bundle(for: HarborTests.self)
        SourceHTTP.stub = { u in
            let n = u.lastPathComponent as NSString
            guard u.host() == "fixture.example", let f = bundle.url(forResource: n.deletingPathExtension, withExtension: n.pathExtension) else { return nil }
            return (try? Data(contentsOf: f)).map { (200, $0) }
        }
    }

    @MainActor func testMangaSources() async throws {
        useFixtures()
        defer { SourceHTTP.stub = nil }
        let store = SourceStore.shared
        for file in ["manga.json", "mangayomi.json", "site.json"] {
            let list = try await store.browse(.manga, "https://fixture.example/\(file)")
            let record: SourceRecord
            if let site = list.site { store.add(site); record = site } else {
                let offer = try XCTUnwrap(list.offers.first, file)
                try await store.install(.manga, offer, repo: list.url)
                record = try XCTUnwrap(store.records.last)
                XCTAssertEqual(record.hash?.count, 64)
                let hash = try XCTUnwrap(record.hash)
                do { try await store.install(.manga, offer, repo: list.url, expected: "x" + hash); XCTFail("a changed source was installed") } catch {}
            }
            defer { store.remove(record) }
            let source = MangaSource.script(record)
            let page = try await source.browse(search: "", page: 1)
            let first = try XCTUnwrap(page.items.first, file)
            let found = try await source.browse(search: "Lighthouse", page: 1)
            XCTAssertFalse(found.items.isEmpty, file)
            let detail = try await source.detail(first)
            XCTAssertEqual(detail.id, first.id)
            let chapters = try await source.chapters(first)
            XCTAssertGreaterThan(chapters.count, 0, file)
            let pages = try await source.pages(try XCTUnwrap(chapters.last))
            XCTAssertFalse(pages.isEmpty, file)
        }
        let list = try await store.browse(.manga, "https://fixture.example/manga.json")
        do { try await store.install(.manga, list.offers[1], repo: list.url); XCTFail("a broken source was installed") } catch {}
        do { _ = try await store.browse(.manga, "http://192.168.1.4/x.json"); XCTFail("a home address was allowed") } catch {}
    }

    @MainActor func testBookSources() async throws {
        useFixtures()
        defer { SourceHTTP.stub = nil }
        let store = SourceStore.shared
        for file in ["ebook.json", "ebook-site.json"] {
            let list = try await store.browse(.ebook, "https://fixture.example/\(file)")
            let record: SourceRecord
            if let site = list.site { store.add(site); record = site } else {
                try await store.install(.ebook, try XCTUnwrap(list.offers.first), repo: list.url)
                record = try XCTUnwrap(store.records.last)
            }
            defer { store.remove(record) }
            let source = BookSource(record: record)
            let books = try await source.browse(search: "", page: 1).books
            let book = try XCTUnwrap(books.first, file)
            XCTAssertEqual(BookSource.find(try XCTUnwrap(book.parts).provider), source)
            let chapters = try await source.chapters(book)
            XCTAssertEqual(chapters.count, 2, file)
            guard case .text(let p, _) = try await source.content(chapters[0].id) else { return XCTFail(file) }
            XCTAssertTrue(p.joined(separator: " ").contains("The ships came home in the morning."), "\(p)")
        }
    }

    // MARK: Reading aloud

    @MainActor func testTextOfAPage() {
        XCTAssertEqual(HTMLText.paragraphs("<html><head><title>No</title></head><body><!-- no --><h1>One &amp; two</h1><p>A&nbsp;b<br/>c <i>d</i>&#8217;s</p><script>x</script><p>* * *</p></body>"),
                       ["One & two", "A b c d’s"])
        XCTAssertEqual(HTMLText.decode("a & b &unknown; &#x41;"), "a & b &unknown; A")
        XCTAssertEqual(Narrator.language(["Il faisait beau ce matin et les enfants jouaient dans le jardin."]), "fr")
    }

    @MainActor func testNarrationStaysInTheChapter() async throws {
        final class Box: @unchecked Sendable { var ids: Set<String> = [] }
        let asked = Box()
        let book = ReadableBook(id: "test-narration", title: "T", load: { [] }, content: { c in
            await MainActor.run { _ = asked.ids.insert(c.id) }
            return .text(["One.", "Two."], images: [])
        })
        let n = Narrator.shared, list = [BookChapter(id: "a", title: "A"), BookChapter(id: "b", title: "B")]
        n.start(book, list, chapter: 0, fraction: 0)
        let begin = Date(), end = begin.addingTimeInterval(90)
        var seen = ""
        while n.isActive, n.error == nil, Date() < end {
            let now = "\(n.phase) line \(n.line) \(n.notice ?? "")"
            if now != seen { seen = now; print("NARRATION", now, Date().timeIntervalSince(begin)) }
            try await Task.sleep(for: .milliseconds(100))
        }
        print("NARRATION ended", Date().timeIntervalSince(begin))
        if n.error != nil { n.stop(); throw XCTSkip("neither Microsoft's voices nor the phone's are here") }
        XCTAssertFalse(n.isActive, "it stops at the end of the chapter")
        XCTAssertEqual(asked.ids, ["a"], "the next chapter is not even fetched")
        XCTAssertEqual(BookShelf.shared.places["test-narration"]?.chapterId, "a")
        n.start(book, list, chapter: 1, fraction: 0)
        while n.phase == .loading, Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        n.skip(5)
        XCTAssertTrue(n.isActive && n.chapter == 1)
        n.stop()
        XCTAssertFalse(n.isActive)
    }

    // MARK: Themes

    /// Text must be readable in every theme: 4.5 to 1 for text, 3 to 1 for notes and signs (WCAG 2).
    func testThemesAreReadable() {
        func light(_ c: Color) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
            let l = [r, g, b].map { $0 <= 0.04045 ? Double($0) / 12.92 : pow((Double($0) + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        func contrast(_ a: Color, _ b: Color) -> Double { let x = light(a) + 0.05, y = light(b) + 0.05; return max(x, y) / min(x, y) }
        XCTAssertEqual(Set(Look.all.map(\.id)).count, Look.all.count)
        for l in Look.all {
            for back in [l.canvas, l.surface, l.elevated] {
                XCTAssertGreaterThan(contrast(l.ink, back), 7, l.id)
                XCTAssertGreaterThan(contrast(l.muted, back), 4.5, l.id)
                XCTAssertGreaterThan(contrast(l.subtle, back), 3, l.id)
                XCTAssertGreaterThan(contrast(l.accent, back), 3, l.id)
            }
            XCTAssertGreaterThan(contrast(l.onAccent, l.accent), l.onAccent == .white ? 2.4 : 4.5, l.id)
            XCTAssertEqual(l.isLight, light(l.canvas) > 0.5, l.id)
        }
    }

    @MainActor func testMenuOpensSections() {
        let n = Navigator.shared, all = MenuItem.all
        func item(_ s: String) -> MenuItem { all.first { $0.title == s }! }
        n.open(item("Books"), in: all)
        XCTAssertEqual(all.filter { n.isOpen($0, in: all) }.map(\.title), ["Books"])
        XCTAssertEqual(MenuItem.main.filter { n.isOpen($0, in: MenuItem.main) }.map(\.title), ["More"])
        XCTAssertEqual(n.path(.more).wrappedValue.count, 1)
        n.open(item("More"), in: all)
        XCTAssertEqual(n.path(.more).wrappedValue.count, 0)
        n.open(item("Home"), in: all)
        XCTAssertEqual(all.filter { n.isOpen($0, in: all) }.map(\.title), ["Home"])
    }

    // MARK: Chapters of an EPUB

    func testPageIsCutAtItsMarks() {
        let page = "<?xml version='1.0'?><html lang='en'><head><title/><style>p > b { }</style></head><body class='x'><p>Before</p><div class='a'><h2>Chapter <a id='one'/>I</h2>"
            + "<p>First <i>text</i>.</p><p>And <span id='two'>second</span> <b>bold</b></p></div><p>End</p></body></html>"
        let m = Markup(page, marks: ["one", "two", "gone"])
        XCTAssertEqual(m.pieces.map(\.link), [nil, 0, 1])
        XCTAssertEqual(m.pieces.map(\.html), ["<p>Before</p><div class='a'></div>", "<div class='a'><h2>Chapter <a id='one'></a>I</h2><p>First <i>text</i>.</p><p>And </p></div>",
                                              "<div class='a'><p><span id='two'>second</span> <b>bold</b></p></div><p>End</p>"])
        XCTAssertTrue(m.page("X").contains("<html lang='en'><head><meta charset=\"utf-8\"><title></title><style>p > b { }</style></head><body class='x'>"))
        XCTAssertTrue(Markup("<html><body><h1>A</h1></body></html>", marks: []).startsWithHeading)
    }

    func testChaptersFollowTheTableOfContents() throws {
        let root = URL.temporaryDirectory.appending(path: "divide-\(UUID())")
        try FileManager.default.createDirectory(at: root.appending(path: "t"), withIntermediateDirectories: true)
        let pages = ["t/a.xhtml": "<html><body><h1>Title</h1><h2 id='c1'>I</h2><p>One</p><h2 id='c2'>II</h2><p>Two</p></body></html>",
                     "t/b.xhtml": "<html><body><p id='m'>More of two</p><h2 id='c3'>III</h2><p>Three</p></body></html>",
                     "t/c.xhtml": "<html><body><h2>License</h2></body></html>"]
        for (n, s) in pages { try Data(s.utf8).write(to: root.appending(path: n)) }
        let nav = "<nav epub:type='toc'><a href='a.xhtml#c1'><span>I</span></a><a href='a.xhtml#c2'>II</a><a href='b.xhtml#c3'>III</a></nav><nav epub:type='page-list'><a href='a.xhtml'>1</a></nav>"
        let links = Epub.Link.contents(nav, in: "t/nav.xhtml")
        XCTAssertEqual(links.map(\.path), ["t/a.xhtml", "t/a.xhtml", "t/b.xhtml"])
        XCTAssertEqual(Epub.Link("../t/a%20b.xhtml#x", in: "n/nav.xhtml", title: "").path, "t/a b.xhtml")
        let made = Epub.divide(["t/a.xhtml", "t/b.xhtml", "t/c.xhtml"], links, root: root) { pages[$0] }
        XCTAssertEqual(made.chapters.map(\.title), ["Title", "I", "II", "III", "License"])
        XCTAssertEqual(made.chapters.map(\.path), ["t/a.xhtml#", "t/a.xhtml#c1", "t/a.xhtml#c2", "t/b.xhtml#c3", "t/c.xhtml#"])
        let book = Epub(title: "", root: root, chapters: made.chapters, marks: made.marks)
        let texts = try made.chapters.map { HTMLText.paragraphs(try String(contentsOf: book.file($0), encoding: .utf8)) }
        XCTAssertEqual(texts, [["Title"], ["I", "One"], ["II", "Two", "More of two"], ["III", "Three"], ["License"]])
        XCTAssertEqual(book.chapter(at: root.appending(path: "t/b.xhtml"), from: 0), 2)
        XCTAssertEqual(book.chapter(at: URL(string: book.file(made.chapters[1]).absoluteString + "#c2")!, from: 1), 2)
        XCTAssertEqual(book.chapter(at: URL(string: book.file(made.chapters[2]).absoluteString + "#m")!, from: 2), 2)
        let ids = made.chapters.map { BookChapter(id: "[\"1\",\"" + $0.path + "\"]", title: "") }
        XCTAssertEqual(ReadableBook.find("[\"1\",\"t/a.xhtml\"]", in: ids, fraction: 0.5), 1)
        XCTAssertEqual(ReadableBook.find("[\"1\",\"t/b.xhtml#c3\"]", in: ids), 3)
    }

    /// A real book: its chapters must be the ones its table of contents names, not the few pages of the file.
    func testGutenbergBookHasItsChapters() async throws {
        let e: Epub
        do {
            let (d, r) = try await URLSession.shared.data(from: URL(string: "https://www.gutenberg.org/ebooks/1342.epub3.images")!)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let f = URL.temporaryDirectory.appending(path: "pride-\(UUID()).epub")
            try d.write(to: f)
            e = try Epub.open(f)
        } catch let x as URLError { throw XCTSkip("Project Gutenberg was not reached: \(x)") }
        let sizes = try e.chapters.map { HTMLText.paragraphs(HTMLText.read(try Data(contentsOf: e.file($0)))).joined().count }
        print("BOOK \(e.chapters.count) chapters from \(Set(e.chapters.flatMap(\.pages)).count) pages, longest \(sizes.max() ?? 0) of \(sizes.reduce(0, +)) characters")
        XCTAssertGreaterThan(e.chapters.count, 60)
        XCTAssertGreaterThan(sizes.reduce(0, +), 600_000)
        XCTAssertLessThan(sizes.max() ?? 0, 60_000)
    }

    func testEdgeToken() {
        XCTAssertEqual(EdgeSpeech.token(ticks: 133_000_000_000_000_000), "5BD0947A8162F1B3-DB68788A027F164C2A83875D4847D557278FA576018396943F1D28019433D6E7")
    }

    func testEdgeMessages() {
        let head = Array("X-RequestId:1\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n".utf8)
        XCTAssertEqual(EdgeSpeech.audio(in: Data([0, UInt8(head.count)] + head + [1, 2, 3])), Data([1, 2, 3]))
        XCTAssertNil(EdgeSpeech.audio(in: Data([0, UInt8(head.count)] + head)))
        XCTAssertNil(EdgeSpeech.audio(in: Data([9, 9, 1])))
        let meta = #"{"Metadata":[{"Type":"WordBoundary","Data":{"Offset":15000000,"Duration":1,"text":{"Text":"a &amp; b","Length":5}}},{"Type":"SessionEnd","Data":{"Offset":1}}]}"#
        XCTAssertEqual(EdgeSpeech.words(in: "Path:audio.metadata\r\n\r\n" + meta), [.init(text: "a & b", at: 1.5)])
        let words = [("One", 0.1), ("two", 0.5), ("Two", 2.0), ("missing", 2.5), ("Three", 4.0)].map { EdgeSpeech.Word(text: $0.0, at: $0.1) }
        let starts = EdgeSpeech.starts(["One two.", "Two.", "* * *", "Three."], words, duration: 6)
        XCTAssertEqual(starts.map { ($0 * 100).rounded() }, [0, 195, 395, 395])
        XCTAssertTrue(EdgeSpeech.ssml("a<b & 'c'\u{1}", voice: "en-US-AvaNeural'/>").contains("<voice name='en-US-AvaNeural'>"))
        XCTAssertTrue(EdgeSpeech.ssml("a<b & 'c'\u{1}", voice: "x").contains(">a&lt;b &amp; &apos;c&apos; <"))
    }

    @MainActor func testNarrationBlocks() {
        let long = String(repeating: "This is one sentence. ", count: 400)
        let blocks = Narrator.blocks(["Title", "Short.", long, "End."])
        XCTAssertEqual(blocks[0].lines, [0, 1])
        XCTAssertTrue(blocks.allSatisfy { $0.texts.joined(separator: "\n\n").utf8.count <= 3600 })
        XCTAssertEqual(blocks.flatMap(\.texts).joined(separator: " ").filter { !$0.isWhitespace }, ("TitleShort." + long + "End.").filter { !$0.isWhitespace })
        XCTAssertTrue(blocks.filter { $0.lines == [2] }.dropLast().allSatisfy { $0.texts[0].hasSuffix(".") })
        XCTAssertEqual(Narrator.split(String(repeating: "\u{645}", count: 100), limit: 50).joined().count, 100)
        XCTAssertEqual(Narrator.voice("ar", among: EdgeVoice.standard), "ar-SA-ZariyahNeural")
    }

    /// The real service. A change on Microsoft's side shows here first.
    func testEdgeVoiceSpeaks() async throws {
        do {
            let c = try await EdgeSpeech.shared.clip(["Welcome to Harbor.", "This is the second paragraph."], voice: "en-US-AvaNeural")
            XCTAssertGreaterThan(c.duration, 2)
            XCTAssertGreaterThan(c.starts[1], 0.5)
            XCTAssertNoThrow(try AVAudioPlayer(contentsOf: c.file))
            let voices = await EdgeSpeech.shared.voices()
            XCTAssertTrue(voices.contains { $0.id == "en-US-AvaNeural" && $0.name == "Ava" })
            print("EDGE spoke \(c.duration) s, second paragraph at \(c.starts[1]) s, \(voices.count) voices")
        } catch { throw XCTSkip("Microsoft's voices were not reached: \(error)") }
    }

    // MARK: Reader settings

    func testNightReadingHours() {
        var n = NightReading(), c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        func at(_ h: Int) -> Date { Date(timeIntervalSince1970: Double(h) * 3600) }
        XCTAssertFalse(n.isActive(at: at(23), calendar: c))
        n.mode = .scheduled
        XCTAssertTrue(n.isActive(at: at(23), calendar: c) && n.isActive(at: at(6), calendar: c))
        XCTAssertFalse(n.isActive(at: at(7), calendar: c) || n.isActive(at: at(20), calendar: c))
        n.end = n.start
        XCTAssertFalse(n.isActive(at: at(21), calendar: c))
    }

    func testMangaSpreads() {
        XCTAssertEqual(PageArt.spreads(5, wide: [], cover: false), [[0, 1], [2, 3], [4]])
        XCTAssertEqual(PageArt.spreads(6, wide: [3], cover: true), [[0], [1, 2], [3], [4, 5]])
        XCTAssertEqual(PageArt.spreads(3, wide: [1], cover: false), [[0], [1], [2]])
    }

    func testBlankBorders() {
        var gray = [UInt8](repeating: 250, count: 100 * 100)
        for y in 20..<90 { for x in 10..<80 { gray[y * 100 + x] = 10 } }
        XCTAssertEqual(PageArt.content(gray: gray, width: 100, height: 100), CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.7))
        XCTAssertNil(PageArt.content(gray: [UInt8](repeating: 250, count: 10_000), width: 100, height: 100))
    }

    func testPassagesWithTheSameWords() {
        let p = ["A", "B", "A", "C"]
        XCTAssertEqual(PassageKey(p, 2).turn, 1)
        XCTAssertEqual(PassageKey.line("A", 1, in: p), 2)
        XCTAssertEqual(PassageKey.line("A", 9, in: p), 2)
        XCTAssertNil(PassageKey.line("Z", 0, in: p))
    }

    func testBookFilter() {
        func b(_ t: String, _ g: [String], _ s: String?, _ l: String?) -> Book { Book(id: t, title: t, author: "", status: s, genres: g, originalLanguage: l) }
        let all = [b("B", ["Science Fiction"], "Completed", "en"), b("A", ["Romance"], "ongoing", "zh-CN")]
        var f = BookFilter()
        f.genre = "Sci-fi"
        XCTAssertEqual(f.apply(all).map(\.title), ["B"])
        f = BookFilter(status: "ongoing", language: "chinese")
        XCTAssertEqual(f.apply(all).map(\.title), ["A"])
        XCTAssertEqual(BookFilter(order: .name).apply(all).map(\.title), ["A", "B"])
    }

    func testCollections() {
        XCTAssertEqual(ReadingCollection.manga.count, 6)
        XCTAssertEqual(ReadingCollection.ebook.count, 13)
        XCTAssertEqual(ReadingCollection.match("The Dune", in: ["Dune Messiah", "Dune"]) { $0 }, "Dune")
        XCTAssertNil(ReadingCollection.match("Dune", in: ["Duel"]) { $0 })
    }

    // MARK: Harbor account

    @MainActor func testSharedIds() {
        XCTAssertTrue(HarborSync.isRecordId("tt1:1:2"))
        XCTAssertFalse(HarborSync.isRecordId("local:x"))
        XCTAssertFalse(HarborSync.isRecordId("a/b"))
        XCTAssertTrue(HarborSync.isPublic("/chapter-1.html"))
        XCTAssertTrue(HarborSync.isPublic("https://a.example.com/x"))
        XCTAssertFalse(HarborSync.isPublic("/home/me/x"))
        XCTAssertFalse(HarborSync.isPublic("C:/x"))
        XCTAssertNil(HarborSync.portableImage("https://a.example.com/x.jpg?key=1"))
        XCTAssertNil(HarborSync.portableImage("https://nas.local/x.jpg"))
        XCTAssertNil(HarborSync.portableImage("http://a.example.com/x.jpg"))
        XCTAssertTrue(WatchDoc.split("tt1|s2e3") == ("tt1", 2, 3))
        XCTAssertTrue(WatchDoc.split("tt1") == ("tt1", nil, nil))
        XCTAssertEqual(Book.parts(Book.route("plugin:books", "/title-1.html"))?.item, "/title-1.html")
    }

    @MainActor func testSyncBothWaysAndConflict() async throws {
        let now = (Date().timeIntervalSince1970 * 1000).rounded()
        var docs: [String: (Int, [String: Any])] = [
            "account:profiles": (1, ["profiles": [["syncId": "p1", "name": "Me", "isPrimary": true], ["syncId": "p2", "name": "Gone", "deletedAt": 5]]]),
            "p1:watchstate": (2, ["v": 1, "items": [
                "owner-1": ["kind": "owner-1", "rows": [String: Any]()],
                "list": ["kind": "list", "rows": ["tt901": ["id": "tt901", "name": "Listed", "type": "movie", "addedAt": now, "extra": 7]]],
                "watching": ["kind": "watching", "rows": ["tt902": ["id": "tt902", "name": "Show", "type": "series", "season": 1, "episode": 2,
                                                                   "positionMs": 60_000, "durationMs": 600_000, "t": now]]],
            ]]),
            "p1:manga": (3, ["v": 1, "items": ["src::m1": ["p": ["id": "src::m1", "title": "M", "sourceId": "all", "chapterId": "src::c1", "chapterLabel": "1", "page": 3,
                                                               "totalPages": 9, "updatedAt": 5], "r": ["src::c0"]]]]),
            "p1:ebookreader": (4, ["v": 1, "items": ["source:plugin%3Abooks:one": ["bookmarks": [["id": "keep"], ["id": "drop", "bookId": "source:plugin%3Abooks:one", "chapterId": "c1", "chapterTitle": "One", "line": 2, "preview": "x", "createdAt": 1]], "resume": ["chapterId": "c1", "chapterTitle": "One", "updatedAt": 5], "line": 4]]]),
        ]
        var rev = 4, pushes = 0, expired = true
        HarborAccount.stub = { method, path, body, token in
            if path.hasSuffix("/login") { return (200, ["token": "old", "refresh": "r1", "user": ["username": "tester"]]) }
            if path.hasSuffix("/token/refresh") {
                guard body?["refresh"] as? String == "r1" else { return (401, ["error": "refresh_invalid"]) }
                expired = false
                return (200, ["token": "new", "refresh": "r2"])
            }
            if path.hasSuffix("/auth/logout") { return (200, [:]) }
            if expired || token != "new" { return (401, ["error": "unauthorized"]) }
            if path.contains("/sync/v1/state") {
                return (200, ["rev": rev, "docs": docs.map { ["key": $0.key, "rev": $0.value.0, "at": 1, "value": $0.value.1] as [String: Any] }])
            }
            if path.contains("/sync/v1/push"), let w = (body?["writes"] as? [[String: Any]])?.first, let k = w["key"] as? String {
                pushes += 1
                // Someone else writes the list just before the first push arrives.
                if pushes == 1, var d = docs[k] { d.0 += 100; docs[k] = d }
                let have = docs[k]
                guard w["baseRev"] as? Int == have?.0 ?? 0 else {
                    return (200, ["results": [["key": k, "ok": false, "current": ["key": k, "rev": have?.0 ?? 0, "value": have?.1 ?? [:]] as [String: Any]] as [String: Any]]])
                }
                rev += 200
                docs[k] = (rev, w["value"] as? [String: Any] ?? [:])
                return (200, ["results": [["key": k, "ok": true, "rev": rev] as [String: Any]]])
            }
            return (404, [:])
        }
        defer { HarborAccount.shared.signOut(); HarborAccount.stub = nil; Self.forgetSlots() }
        UserDefaults.standard.removeObject(forKey: "harbor.sync.slot")
        try await HarborAccount.shared.signIn(username: "tester", password: "x")
        let sync = HarborSync.shared
        await sync.sync(force: true)
        XCTAssertNil(sync.error)
        XCTAssertEqual(sync.profiles.map(\.name), ["Me"])
        XCTAssertTrue(Library.shared.isSaved("tt901"))
        XCTAssertEqual(Library.shared.entries["tt902"]?.videoId, "tt902:1:2")
        XCTAssertEqual(Library.shared.entries["tt902"]?.current?.position, 60)
        XCTAssertEqual(MangaShelf.shared.progress["m1"]?.chapterId, "c1")
        XCTAssertEqual(MangaShelf.shared.read["m1"], ["c0"])
        XCTAssertEqual(BookShelf.shared.places["source:plugin%3Abooks:one"]?.line, 4)
        let mark = try XCTUnwrap(BookShelf.shared.marks["source:plugin%3Abooks:one"]?.first)
        XCTAssertEqual(mark.id, "drop")
        BookShelf.shared.unmark(mark)
        BookShelf.shared.mark(mark.bookId, BookChapter(id: "c2", title: "Two"), line: 7, preview: "New")

        Library.shared.toggleSaved(Meta(id: "tt903", type: "movie", name: "New"))
        Library.shared.toggleSaved(Meta(id: "tt901", type: "movie", name: "Listed"))
        MangaShelf.shared.record(Manga(id: "m1", source: "src", title: "M"), MangaChapter(id: "c2", title: "2"), page: 8, of: 9)
        BookShelf.shared.record("source:plugin%3Abooks:one", BookChapter(id: "c2", title: "Two"), index: 1, of: 2, fraction: 0.5)
        await sync.sync(force: true)
        XCTAssertNil(sync.error)
        XCTAssertEqual(sync.waiting, 0)
        let watch = HarborSync.items(docs["p1:watchstate"]?.1 ?? [:])
        XCTAssertNotNil(watch["owner-1"], "groups this app does not know must stay")
        let list = (watch["list"] as? [String: Any])?["rows"] as? [String: Any]
        XCTAssertNotNil(list?["tt903"])
        XCTAssertNil(list?["tt901"])
        let manga = HarborSync.items(docs["p1:manga"]?.1 ?? [:])["src::m1"] as? [String: Any]
        XCTAssertEqual((manga?["p"] as? [String: Any])?["chapterId"] as? String, "src::c2")
        XCTAssertEqual((manga?["p"] as? [String: Any])?["sourceId"] as? String, "all")
        XCTAssertEqual(manga?["r"] as? [String], ["src::c0", "src::c2"])
        let reader = HarborSync.items(docs["p1:ebookreader"]?.1 ?? [:])["source:plugin%3Abooks:one"] as? [String: Any]
        let marks = reader?["bookmarks"] as? [[String: Any]] ?? []
        XCTAssertEqual(marks.count, 2)
        XCTAssertEqual(marks.first?["id"] as? String, "keep", "a bookmark this app cannot read stays")
        XCTAssertEqual(marks.last?["line"] as? Int, 7)
        XCTAssertNil(reader?["unmarked"])
        XCTAssertEqual((reader?["resume"] as? [String: Any])?["chapterId"] as? String, "c2")
    }

    private static func forgetSlots() { for k in ["harbor.sync.slot", "harbor.sync.lists"] { UserDefaults.standard.removeObject(forKey: k) } }

    @MainActor func testProfilesListsNotesAndMusicSync() async throws {
        let now = HarborSync.now
        func song(_ n: Int) -> [String: Any] { ["id": "deezer:track:\(n)", "connectorId": "catalog", "title": "Song \(n)", "artist": "A", "artwork": "", "durationSeconds": 9, "durationLabel": "0:09", "explicit": false, "mediaKind": "audio", "extra": 1] }
        var docs: [String: (Int, [String: Any])] = [
            "account:profiles": (1, ["profiles": [["syncId": "q1", "name": "One", "isPrimary": true, "settingsLinked": true, "color": "#7dd3fc", "later": 5],
                                                  ["syncId": "q2", "name": "Two", "settingsLinked": true, "kid": ["age": 7, "curfewMinutes": 30], "lockedTabs": ["library": true]]]]),
            "q1:mangafav": (2, ["v": 1, "items": ["b:bm1": ["b": ["id": "bm1", "mangaId": "src::m1", "title": "M", "sourceId": "all", "chapterId": "src::c1", "chapterLabel": "1", "page": 3, "totalPages": 9, "name": "x", "createdAt": now]]]]),
            "q1:mangalists": (3, ["v": 1, "items": ["l1": ["id": "l1", "name": "L", "createdAt": now, "updatedAt": now, "coverImage": "keep", "items": [["id": "m1", "type": "manga", "name": "M", "addedAt": now, "extra": 1], ["id": "m2", "type": "manga", "name": "N", "addedAt": now]]]]]),
            "q1:annotations": (4, ["v": 1, "items": ["source:plugin%3Abooks:one": ["kind": "source:plugin%3Abooks:one", "rows": ["an1": ["id": "an1", "chapterId": "c1", "ranges": [["line": 0, "start": 1, "end": 4]], "text": "abc", "color": "#f2c867", "density": 58, "title": "", "body": "", "tags": [String](), "reference": false, "createdAt": now, "extra": 1]]]]]),
            "q1:music": (5, ["v": 1, "items": ["like:deezer:track:1": ["like": song(1)], "list:p": ["name": "P", "tracks": [song(1), song(2)]], "pin:z": ["pin": 1], "history": ["history": [song(2)]]]]),
        ]
        var rev = 5, steal = true
        HarborAccount.stub = { _, path, body, _ in
            if path.hasSuffix("/login") { return (200, ["token": "t", "refresh": "r", "user": ["username": "tester"]]) }
            if path.contains("/sync/v1/state") { return (200, ["rev": rev, "docs": docs.map { ["key": $0.key, "rev": $0.value.0, "value": $0.value.1] as [String: Any] }]) }
            if path.contains("/sync/v1/push"), let w = (body?["writes"] as? [[String: Any]])?.first, let k = w["key"] as? String {
                if k == "account:profiles", steal, var d = docs[k] { steal = false; rev += 1; d.0 = rev; d.1["other"] = true; docs[k] = d }
                guard w["baseRev"] as? Int == docs[k]?.0 ?? 0 else {
                    return (200, ["results": [["key": k, "ok": false, "current": ["key": k, "rev": docs[k]?.0 ?? 0, "value": docs[k]?.1 ?? [:]] as [String: Any]] as [String: Any]]])
                }
                rev += 1
                docs[k] = (rev, w["value"] as? [String: Any] ?? [:])
                return (200, ["results": [["key": k, "ok": true, "rev": rev] as [String: Any]]])
            }
            return (404, [:])
        }
        defer { HarborAccount.shared.signOut(); HarborAccount.stub = nil; Self.forgetSlots() }
        Self.forgetSlots()
        try await HarborAccount.shared.signIn(username: "tester", password: "x")
        let sync = HarborSync.shared, marks = MangaShelf.shared, lists = MangaLists.shared, notes = BookNotes.shared, music = MusicShelf.shared
        await sync.sync(force: true)
        XCTAssertNil(sync.error)
        XCTAssertEqual(sync.profile?.id, "q1")
        XCTAssertEqual(marks.marks["bm1"]?.mangaId, "m1")
        XCTAssertEqual(marks.marks["bm1"]?.chapterId, "c1")
        let l = try XCTUnwrap(lists.lists.first { $0.id == "l1" })
        XCTAssertEqual(l.items.count, 2)
        let book = "source:plugin%3Abooks:one"
        var note = try XCTUnwrap(notes.notes[book]?.first)
        XCTAssertTrue(music.isLiked("deezer:track:1"))
        let list = try XCTUnwrap(music.lists.first { $0.id == "p" })

        lists.remove("m1", from: l)
        lists.toggle(Manga(id: "m3", source: "src", title: "O"), in: l)
        note.body = "Mine"
        notes.put(note, in: book)
        music.toggleLike(Song(Track(id: "deezer:track:1", title: "", artist: "", album: nil, artwork: nil, url: nil)).track)
        let sub = Track(id: "sub:9", title: "Own", artist: "Me", album: nil, artwork: nil, url: nil)
        music.toggleLike(sub)
        music.remove(["deezer:track:1"], from: list)
        music.add(sub, to: list)
        marks.mark(Manga(id: "m1", source: "src", title: "M"), MangaChapter(id: "c2", title: "Two"), page: 0, of: 5)
        await sync.sync(force: true)
        XCTAssertNil(sync.error)
        XCTAssertEqual(sync.waiting, 0)
        func item(_ doc: String, _ key: String) -> [String: Any]? { HarborSync.items(docs[doc]?.1 ?? [:])[key] as? [String: Any] }
        let sent = item("q1:mangalists", "l1")
        XCTAssertEqual((sent?["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["m2", "m3"])
        XCTAssertEqual(sent?["coverImage"] as? String, "keep")
        XCTAssertNil(sent?["removed"])
        let row = (item("q1:annotations", book)?["rows"] as? [String: Any])?["an1"] as? [String: Any]
        XCTAssertEqual(row?["body"] as? String, "Mine")
        XCTAssertEqual(row?["extra"] as? Int, 1, "fields this app does not know stay")
        XCTAssertNil(item("q1:music", "like:deezer:track:1"))
        XCTAssertNil(item("q1:music", "like:sub:9"), "songs of a home server stay on the phone")
        XCTAssertNotNil(item("q1:music", "pin:z"))
        XCTAssertEqual((item("q1:music", "list:p")?["tracks"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["deezer:track:2"])
        XCTAssertEqual(HarborSync.items(docs["q1:mangafav"]?.1 ?? [:]).keys.filter { $0.hasPrefix("b:") }.count, 2)

        // Another device changes the profiles at the same moment.
        var draft = ProfileDraft(color: "#fb7185")
        draft.name = " New "
        try await sync.editProfiles { draft.written(to: $0, id: "s_new", isNew: true, was: nil, now: now) }
        XCTAssertEqual(sync.profiles.map(\.name), ["One", "Two", "New"])
        XCTAssertEqual(docs["account:profiles"]?.1["other"] as? Bool, true)
        XCTAssertEqual(((docs["account:profiles"]?.1["profiles"] as? [[String: Any]])?.first)?["later"] as? Int, 5)
        try await sync.editProfiles { ProfileDraft.deleted("s_new", from: $0, now: now) }
        XCTAssertEqual(sync.profiles.count, 2)
        XCTAssertEqual((docs["account:profiles"]?.1["profiles"] as? [[String: Any]])?.count, 3, "a deleted profile leaves its row")

        // Each profile has its own data, and what was not sent waits for its owner.
        AddonStore.shared.merge([Addon(transportUrl: "https://a.example/manifest.json", manifest: try JSONDecoder().decode(Manifest.self, from: Data(#"{"id":"a","name":"A","version":"1"}"#.utf8)))])
        await sync.choose(try XCTUnwrap(sync.profiles.last))
        XCTAssertEqual(sync.profile?.id, "q2")
        XCTAssertTrue(music.likes.isEmpty)
        XCTAssertTrue(notes.notes.isEmpty)
        XCTAssertTrue(marks.marks.isEmpty)
        XCTAssertFalse(AddonStore.shared.addons.contains { $0.transportUrl.contains("a.example") })
        XCTAssertEqual(lists.lists.count, 1, "linked profiles share their lists")
        XCTAssertTrue(Access.isKid)
        XCTAssertFalse(Access.allows(.library))
        XCTAssertFalse(Access.allows(.music))
        XCTAssertFalse(MenuItem.shown.contains { $0.title == "Settings" })
        let gate = ProfileGate.shared
        gate.watched(29 * 60)
        XCTAssertFalse(gate.isTimeUp)
        gate.watched(60)
        XCTAssertTrue(gate.isTimeUp)
        gate.unlockToday()
        XCTAssertFalse(gate.isTimeUp)
        UserDefaults.standard.removeObject(forKey: "profile.time.q2")
        await sync.choose(try XCTUnwrap(sync.profiles.first))
        XCTAssertTrue(music.isLiked("sub:9"))
        XCTAssertEqual(notes.notes[book]?.count, 1)
        XCTAssertTrue(AddonStore.shared.addons.contains { $0.transportUrl.contains("a.example") })
        await sync.sync(force: true)
        XCTAssertEqual(marks.marks.count, 2)
        XCTAssertTrue(music.isLiked("sub:9"), "the account does not know this song, so it cannot remove it")
    }

    /// The first version gave every profile the Stremio library of the first one.
    @MainActor func testTitlesOfAnotherProfileLeaveContinueWatching() async throws {
        let now = HarborSync.now
        let own: [String: Any] = ["id": "tt702", "name": "Mine", "type": "series", "season": 1, "episode": 1, "positionMs": 60_000, "durationMs": 600_000, "t": now]
        let docs: [String: [String: Any]] = [
            "account:profiles": ["profiles": [["syncId": "w1", "name": "One", "isPrimary": true], ["syncId": "w2", "name": "Two"]]],
            "w2:watchstate": ["v": 1, "items": ["watching": ["kind": "watching", "rows": ["tt702": own]]]],
        ]
        HarborAccount.stub = { _, path, _, _ in
            if path.hasSuffix("/login") { return (200, ["token": "t", "refresh": "r", "user": ["username": "tester"]]) }
            if path.contains("/sync/v1/state") { return (200, ["rev": 1, "docs": docs.map { ["key": $0.key, "rev": 1, "value": $0.value] as [String: Any] }]) }
            if path.hasSuffix("/sessions/read") { return (200, ["on": true, "sessions": [["profile": "w1", "userId": "u1", "authKey": "k1"]]]) }
            return (404, [:])
        }
        func item(_ id: String) -> [String: Any] {
            ["_id": id, "name": id, "type": "movie", "_mtime": ISODate.string(Date()), "state": ["timeOffset": 600_000, "duration": 6_000_000, "video_id": id, "lastWatched": ISODate.string(Date())] as [String: Any]]
        }
        StremioAccount.stub = { path, _ in
            switch path {
            case "login": return ["authKey": "k1", "user": ["email": "one"]] as [String: Any]
            case "getUser": return ["_id": "u1", "email": "one"]
            case "datastoreGet": return [item("tt701"), item("tt702")]
            default: return ["addons": [Any]()]
            }
        }
        defer { StremioAccount.shared.signOut(); HarborAccount.shared.signOut(); HarborAccount.stub = nil; StremioAccount.stub = nil; Self.forgetSlots() }
        Self.forgetSlots()
        try await HarborAccount.shared.signIn(username: "tester", password: "x")
        let sync = HarborSync.shared, library = Library.shared
        await sync.sync(force: true)
        await sync.choose(try XCTUnwrap(sync.profiles.last))
        // As the first version left it: the second profile with the account and the titles of the first.
        try await StremioAccount.shared.signIn(email: "one", password: "x")
        XCTAssertTrue(library.continueWatching.contains { $0.id == "tt701" })
        sync.sortProfiles()
        XCTAssertFalse(StremioAccount.shared.isSignedIn)
        await sync.sync(force: true)
        XCTAssertNil(sync.error)
        XCTAssertEqual(library.continueWatching.map(\.id), ["tt702"])
        XCTAssertEqual(library.entries["tt702"]?.name, "Mine")
        XCTAssertFalse(StremioAccount.shared.isSignedIn, "the account belongs to the first profile")
    }

    func testPinsHashLikeTheDesktop() {
        // createHash("sha256").update("harbor-profile-v1|1234")
        XCTAssertEqual(ProfileLock.hash("1234"), "01518c38d87661a706edc3935059fcdef892261e32f8aec8cc7ac549b5d17284")
        defer { ProfileLock.forget(["pin-test"]) }
        ProfileLock.set("1234", .profile, "pin-test")
        XCTAssertTrue(ProfileLock.opens("1234", .profile, "pin-test"))
        XCTAssertFalse(ProfileLock.opens("1235", .profile, "pin-test"))
        XCTAssertFalse(ProfileLock.isSet(.parent, "pin-test"))
        ProfileLock.set(nil, .profile, "pin-test")
        XCTAssertFalse(ProfileLock.isSet(.profile, "pin-test"))
    }

    @MainActor func testKidsSeeOnlyFamilyTitles() {
        func title(_ genres: [String], released: String? = nil) -> Meta { var m = Meta(id: "x", type: "movie", name: "x"); m.genres = genres; m.released = released; return m }
        XCTAssertTrue(Access.forKids(title(["Family", "Adventure"])))
        XCTAssertTrue(Access.forKids(title(["Animation", "Comedy"])))
        XCTAssertFalse(Access.forKids(title(["Animation"])))
        XCTAssertFalse(Access.forKids(title(["Family", "Horror"])))
        XCTAssertFalse(Access.forKids(title([])))
        XCTAssertFalse(Access.forKids(title(["Family"], released: "2999-01-01T00:00:00.000Z")))
    }

    func testSailInArrivesAtTheLogo() {
        let l = Sail.Lockup(width: 1000), begin = Sail.pose(0, l), end = Sail.pose(Sail.end, l)
        XCTAssertEqual(begin.boats[0].x, 0.4 * l.total, accuracy: 0.5)
        XCTAssertEqual(begin.boats[0].scale, 1.66, accuracy: 0.01)
        XCTAssertTrue(begin.boats.allSatisfy { $0.opacity == 0 })
        for (i, b) in end.boats.enumerated() {
            XCTAssertEqual(b.opacity, i == end.boats.count - 1 ? 1 : 0, accuracy: 0.02)
        }
        XCTAssertEqual(end.boats.last?.x ?? 9, 0, accuracy: 0.5)
        XCTAssertEqual(end.words.last?.x ?? 9, 0, accuracy: 0.5)
        XCTAssertEqual(end.words.last?.opacity ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(end.edge, 0, accuracy: 0.5)
        XCTAssertLessThan(Sail.Lockup(width: 390).total, 390)
    }

    func testSongsMatchDespiteTheirVersion() {
        func t(_ title: String, _ artist: String) -> Track { Track(id: title, title: title, artist: artist, album: nil, artwork: nil, url: nil) }
        XCTAssertNotNil(MusicShelf.match(t("Café (Remastered 2011)", "The Band"), in: [t("Cafe", "The Band feat. X")]))
        XCTAssertNil(MusicShelf.match(t("Cafe", "The Band"), in: [t("Cafe", "Someone")]))
        XCTAssertNil(MusicShelf.match(t("Cafe", "The Band"), in: [t("Cafeteria", "The Band")]))
    }

    @MainActor func testProfilePicturesAreInTheApp() {
        XCTAssertGreaterThan(ProfileFace.all.count, 50)
        for a in ProfileFace.all + ProfileFace.kids { XCTAssertNotNil(ProfileFace.picture(a), a) }
        XCTAssertNil(ProfileFace.picture("https://example.com/a.webp"))
    }

    func testReferencesMarkEveryWholeWord() {
        let p = ["Mara met Mará.", "Maradona and mara"]
        XCTAssertEqual(PaintedPassage.places(of: "Mara", in: p[0]), [0..<4, 9..<13])
        let n = BookNote(id: "a", chapterId: "c", chapterLabel: nil, volumeLabel: nil, ranges: [.init(line: 0, start: 0, end: 4)], text: "Mara", color: "#f2c867", density: 58, title: "", body: "", tags: [], reference: true, createdAt: 0)
        XCTAssertEqual(PaintedPassage.all([n], in: p).map { [$0.key.text == p[0] ? 0 : 1, $0.start, $0.end] }, [[0, 0, 4], [0, 9, 13], [1, 13, 17]])
    }

    @MainActor func testMarkedWordsAndHighlightsInAPage() async throws {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: c)
        w.loadHTMLString("<!doctype html><body><p>  One\n <b>two</b>  th\u{ad}ree</p><p id=b>Four five</p></body>", baseURL: nil)
        for _ in 0..<100 where w.isLoading { try await Task.sleep(for: .milliseconds(100)) }
        _ = try? await w.evaluateJavaScript(BookPage.script + ";1")
        _ = try await w.evaluateJavaScript("(function(){var s=getSelection(),r=document.createRange();r.setStart(document.querySelector('b').firstChild,0);r.setEnd(document.getElementById('b').firstChild,4);s.removeAllRanges();s.addRange(r);return 1})()")
        let picked = PagePick.read(try await w.evaluateJavaScript("harbor.pick()"))
        XCTAssertEqual(picked, [PagePick(text: "One two three", turn: 0, start: 4, end: 13), PagePick(text: "Four five", turn: 0, start: 0, end: 4)])
        let painted = try await w.evaluateJavaScript("harbor.paint([['n1','One two three',0,8,13,'hb-a'],['n2','Four five',0,5,99,'hb-a']])") as? Int
        XCTAssertEqual(painted, 2)
        let hit = try await w.evaluateJavaScript("(function(){var h=[...CSS.highlights.get('hb-a')],b=h[1].getClientRects()[0];return [h[0].toString().replace('\u{ad}',''),harbor.note(b.left+3,b.top+3)]})()") as? [String]
        XCTAssertEqual(hit, ["three", "n2"])
    }

    func testAwardsShowWinsOnceAndFirst() {
        let a = TitleFactsLoader.sorted([.init(name: "X Prize", year: 2020, won: true), .init(name: "Academy Award for Best Sound", year: 2022, won: false),
                                         .init(name: "Academy Award for Best Sound", year: 2022, won: true), .init(name: "BAFTA", year: 2022, won: false)])
        XCTAssertEqual(a.map(\.name), ["Academy Award for Best Sound", "X Prize", "BAFTA"])
    }
}
