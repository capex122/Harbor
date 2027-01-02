import Foundation
import Observation

/// Optional sign-in: brings the account's addons and library, and writes progress back.
@MainActor @Observable
final class StremioAccount {
    static let shared = StremioAccount()
    private(set) var email: String?
    private(set) var isSyncing = false
    @ObservationIgnored private var authKey: String?
    @ObservationIgnored private var lastSync = Date.distantPast
    @ObservationIgnored private var pushes: [String: Task<Void, Never>] = [:]

    var isSignedIn: Bool { email != nil }

    init() {
        authKey = Keychain.get("stremio.authKey")
        email = authKey == nil ? nil : (UserDefaults.standard.string(forKey: "stremio.email") ?? "Signed in")
    }

    /// Every profile has its own Stremio account.
    func swap(from old: String, to new: String) {
        let d = UserDefaults.standard
        Keychain.set(authKey, "stremio.authKey." + old)
        d.set(email, forKey: "stremio.email." + old)
        authKey = Keychain.get("stremio.authKey." + new)
        email = authKey == nil ? nil : (d.string(forKey: "stremio.email." + new) ?? "Signed in")
        Keychain.set(authKey, "stremio.authKey")
        d.set(email, forKey: "stremio.email")
        lastSync = .distantPast
    }

    // MARK: A session of an unknown profile

    private static let asideKey = "stremio.authKey.aside"
    @ObservationIgnored private var aside: String?
    /// Until now all profiles used one Stremio account. It rests here until it is known whose it is, so that its
    /// library cannot get into the profile of somebody else.
    func setAside() {
        guard let key = authKey else { return }
        aside = key
        Keychain.set(key, Self.asideKey)
        UserDefaults.standard.set(email, forKey: "stremio.email.aside")
        authKey = nil
        email = nil
        Keychain.set(nil, "stremio.authKey")
        UserDefaults.standard.removeObject(forKey: "stremio.email")
    }
    /// The user and the titles of that session. Nil if there is none or it has ended.
    func askAside() async throws -> (user: String, titles: Set<String>)? {
        guard let key = aside ?? Keychain.get(Self.asideKey) else { return nil }
        aside = key
        do {
            guard let user = (try await Self.call("getUser", ["authKey": key]) as? [String: Any])?["_id"] as? String else { throw URLError(.cannotParseResponse) }
            let items = try await Self.call("datastoreGet", ["authKey": key, "collection": "libraryItem", "ids": [String](), "all": true]) as? [[String: Any]] ?? []
            return (user, Set(items.compactMap { $0["_id"] as? String }))
        } catch is Refused { return nil }
    }
    func give(asideTo owners: [String], active: String) {
        if let key = aside {
            let d = UserDefaults.standard, name = d.string(forKey: "stremio.email.aside") ?? "Signed in"
            for o in owners {
                if o != active { Keychain.set(key, "stremio.authKey." + o); d.set(name, forKey: "stremio.email." + o) }
                else if authKey == nil {
                    authKey = key
                    email = name
                    Keychain.set(key, "stremio.authKey")
                    d.set(name, forKey: "stremio.email")
                    lastSync = .distantPast
                }
            }
        }
        aside = nil
        Keychain.set(nil, Self.asideKey)
        UserDefaults.standard.removeObject(forKey: "stremio.email.aside")
    }

    struct Refused: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Lets the tests answer without the real service.
    nonisolated(unsafe) static var stub: ((_ path: String, _ body: [String: Any]) throws -> Any)?

    private nonisolated static func call(_ path: String, _ body: [String: Any]) async throws -> Any {
        if let stub { return try stub(path, body) }
        guard let url = URL(string: "https://api.strem.io/api/\(path)") else { throw URLError(.badURL) }
        let data = try await HTTP.postJSON(url, body: body)
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        if let e = o["error"] as? [String: Any] {
            throw Refused(message: e["message"] as? String ?? "Stremio refused the request.")
        }
        guard let r = o["result"], !(r is NSNull) else { throw URLError(.cannotParseResponse) }
        return r
    }

    func signIn(email: String, password: String) async throws {
        let r = try await Self.call("login", ["email": email, "password": password, "facebook": false])
        guard let o = r as? [String: Any], let key = o["authKey"] as? String, !key.isEmpty else {
            throw Refused(message: "Stremio did not return a session.")
        }
        authKey = key
        Keychain.set(key, "stremio.authKey")
        self.email = (o["user"] as? [String: Any])?["email"] as? String ?? email
        UserDefaults.standard.set(self.email, forKey: "stremio.email")
        try await sync(force: true)
    }

    /// A session the user already has through the Harbor account. Stremio is asked whether it is still good.
    func adopt(session key: String) async throws {
        let slot = UserDefaults.standard.string(forKey: HarborSync.slot)
        guard let user = try await Self.call("getUser", ["authKey": key]) as? [String: Any], user["_id"] is String else { throw URLError(.cannotParseResponse) }
        guard !isSignedIn, slot == UserDefaults.standard.string(forKey: HarborSync.slot) else { return }
        authKey = key
        Keychain.set(key, "stremio.authKey")
        email = user["email"] as? String ?? "Signed in"
        UserDefaults.standard.set(email, forKey: "stremio.email")
        try await sync(force: true)
    }

    func signOut() {
        if let key = authKey { Task { _ = try? await Self.call("logout", ["authKey": key]) } }
        authKey = nil
        email = nil
        Keychain.set(nil, "stremio.authKey")
        UserDefaults.standard.removeObject(forKey: "stremio.email")
    }

    /// At most every 15 minutes unless the user pulls to refresh. There is no background polling.
    func sync(force: Bool = false) async throws {
        guard let key = authKey, !isSyncing, force || Date().timeIntervalSince(lastSync) > 900 else { return }
        isSyncing = true
        defer { isSyncing = false }
        let result = try await Self.call("addonCollectionGet", ["authKey": key, "type": "user", "update": false])
        // Another profile may have been chosen while the answer was on its way.
        guard key == authKey else { return }
        if let list = (result as? [String: Any])?["addons"],
           let data = try? JSONSerialization.data(withJSONObject: list),
           let addons = try? JSONDecoder().decode(LossyArray<Addon>.self, from: data).values {
            AddonStore.shared.merge(addons)
        }
        let items = try await Self.call("datastoreGet",
            ["authKey": key, "collection": "libraryItem", "ids": [String](), "all": true]) as? [[String: Any]] ?? []
        guard key == authKey else { return }
        Library.shared.adopt(items.compactMap(Self.entry))
        lastSync = Date()
    }

    /// A Stremio libraryItem as this app keeps it. Times there are milliseconds.
    nonisolated static func entry(_ o: [String: Any]) -> LibraryEntry? {
        guard let id = o["_id"] as? String, let name = o["name"] as? String else { return nil }
        let type = o["type"] as? String ?? "movie"
        let modified: Date
        if let s = o["_mtime"] as? String { modified = ISODate.parse(s) ?? .distantPast }
        else if let n = o["_mtime"] as? NSNumber { modified = Date(timeIntervalSince1970: n.doubleValue / 1000) }
        else { modified = .distantPast }
        var e = LibraryEntry(id: id, type: type, name: name)
        e.poster = o["poster"] as? String
        e.background = o["background"] as? String
        e.modified = modified
        let removed = o["removed"] as? Bool ?? false
        let temp = o["temp"] as? Bool ?? false
        e.saved = !removed && !temp
        if removed && !temp { return e }
        guard let state = o["state"] as? [String: Any] else { return e }
        let offset = ((state["timeOffset"] as? NSNumber)?.doubleValue ?? 0) / 1000
        let duration = ((state["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000
        let video = (state["video_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (type == "movie" ? id : nil)
        e.videoId = video
        let parts = video?.split(separator: ":").map(String.init) ?? []
        if parts.count >= 3, let s = Int(parts[parts.count - 2]), let n = Int(parts[parts.count - 1]) {
            e.season = id.hasPrefix("tt") ? s : nil
            e.episode = n
        }
        if let video, offset > 0 {
            e.lastWatched = (state["lastWatched"] as? String).flatMap(ISODate.parse) ?? modified
            let p = Progress(position: offset, duration: duration, at: modified)
            e.progress[video] = p
            if p.isFinished { e.watched.insert(video) }
        }
        return e
    }

    func push(_ e: LibraryEntry, played: Video? = nil, progress: Progress? = nil) {
        // Harbor keeps anime-catalog ids out of the Stremio cloud (libraryPut in src/lib/stremio.ts).
        guard let key = authKey, e.id.hasPrefix("tt") || e.id.hasPrefix("tmdb:") else { return }
        let before = pushes[e.id]
        pushes[e.id] = Task {
            await before?.value
            await Self.write(key, e, played, progress)
        }
    }

    /// Reads the account's record first and changes only what this app knows, so fields written by other apps
    /// (such as the watched-episodes bitfield) survive. If the read fails, nothing is written.
    private nonisolated static func write(_ key: String, _ e: LibraryEntry, _ video: Video?, _ p: Progress?) async {
        guard let got = try? await call("datastoreGet",
            ["authKey": key, "collection": "libraryItem", "ids": [e.id], "all": false]) as? [[String: Any]] else { return }
        let item = record(e, video, p, base: got.first { $0["_id"] as? String == e.id }, now: Date())
        _ = try? await call("datastorePut", ["authKey": key, "collection": "libraryItem", "changes": [item]])
    }

    /// Mirrors `recordAfter` in src/lib/stremio-play-record.ts.
    nonisolated static func record(_ e: LibraryEntry, _ video: Video?, _ p: Progress?,
                                   base: [String: Any]?, now: Date) -> [String: Any] {
        let at = ISODate.string(now)
        var item = base ?? [:]
        var state = item["state"] as? [String: Any] ?? [:]
        let defaults: [String: Any] = [
            "lastWatched": NSNull(), "timeWatched": 0, "timeOffset": 0, "overallTimeWatched": 0, "timesWatched": 0,
            "flaggedWatched": 0, "duration": 0, "video_id": NSNull(), "watched": NSNull(),
            "lastVidReleased": NSNull(), "noNotif": false,
        ]
        state.merge(defaults) { mine, _ in mine }
        if let video, let p {
            let ms = Int(p.position * 1000)
            if let old = state["video_id"] as? String, old != video.id {
                state["overallTimeWatched"] = (state["overallTimeWatched"] as? Int ?? 0) + (state["timeWatched"] as? Int ?? 0)
                state["flaggedWatched"] = 0
            }
            if p.isFinished {
                if (state["flaggedWatched"] as? Int ?? 0) == 0 { state["timesWatched"] = (state["timesWatched"] as? Int ?? 0) + 1 }
                state["flaggedWatched"] = 1
            } else if ms >= 45_000 {
                state["flaggedWatched"] = 0
            }
            state["lastWatched"] = at
            state["timeWatched"] = ms
            state["timeOffset"] = ms
            state["duration"] = Int(p.duration * 1000)
            state["video_id"] = video.id
        }
        item["_id"] = e.id
        item["name"] = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? e.name
        item["type"] = item["type"] as? String ?? (e.type == "movie" ? "movie" : "series")
        item["poster"] = e.poster ?? item["poster"] ?? NSNull()
        item["posterShape"] = item["posterShape"] as? String ?? "poster"
        if video == nil {
            // The user pressed Save or Remove.
            item["removed"] = !e.saved
            item["temp"] = !e.saved && e.lastWatched != nil
        } else {
            // Playing a title neither puts it into the account's library nor takes it out, whatever this phone
            // believes: it may not have synced yet.
            let wasRemoved = base?["removed"] as? Bool ?? true
            let wasTemp = base?["temp"] as? Bool ?? true
            item["removed"] = wasRemoved
            item["temp"] = wasRemoved || wasTemp
        }
        item["_ctime"] = item["_ctime"] as? String ?? at
        item["_mtime"] = at
        item["state"] = state
        item["behaviorHints"] = item["behaviorHints"] as? [String: Any]
            ?? ["defaultVideoId": NSNull(), "featuredVideoId": NSNull(), "hasScheduledVideos": false]
        return item
    }
}
