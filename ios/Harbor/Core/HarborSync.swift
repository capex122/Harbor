import Foundation
import Observation
import UIKit

/// Keeps this phone and the desktop app in step through the user's Harbor account.
///
/// The account holds one document for each kind of data, and the desktop writes many records into them that this app
/// has no use for. So this app never writes a document of its own making: it changes single records in the server's
/// copy, and sends that with the revision it changed. If someone else was faster, the change is made again on the
/// newer copy.
@MainActor @Observable
final class HarborSync {
    static let shared = HarborSync()

    enum Section: String, Codable, CaseIterable { case watchstate, manga, mangafav, mangalists, ebooks, ebookreader, ebookextensions, annotations, music }
    struct Kid: Codable, Hashable { var age: Int; var curfewMinutes: Int? }
    struct Profile: Codable, Hashable, Identifiable {
        var id: String; var name: String; var isPrimary: Bool; var isLinked: Bool
        /// "/avatars/<id>.webp" or "/kids/avatars/kid-<n>.webp", which this app has too.
        var avatar: String?
        var color: String?
        var kid: Kid?
        /// Sections of the app that are hidden from this profile.
        var lockedTabs: [String: Bool]?
        func hides(_ tab: String) -> Bool { lockedTabs?[tab] == true }
    }
    struct Edit: Codable { var section: Section; var key: String; var value: Data?; var at: Double }
    private struct State: Codable {
        var profiles: [Profile] = []
        var profile: String?
        var rev = 0
        var revs: [String: Int] = [:]
        var edits: [Edit] = []
        /// Changes of the other profiles that could not be sent before the user switched.
        var parked: [String: [Edit]]?
        var sorting: Sorting?
    }
    /// In the first version the Stremio account stayed the same when the profile changed, so the titles of its owner got
    /// into the library of every profile, and from there into Continue watching. This takes them out again, once.
    private struct Sorting: Codable { var owners: [String] = []; var titles: [String]?; var done: Set<String> = [] }

    private var state: State
    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    private(set) var error: String?
    /// Sources of the account that could not be brought to this phone.
    private(set) var missing: [String] = []
    var profiles: [Profile] { state.profiles }
    var profile: Profile? { state.profiles.first { $0.id == state.profile } }
    var waiting: Int { state.edits.count }

    @ObservationIgnored private var docs: [String: [String: Any]] = [:]
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var restoring: Task<Void, Never>?
    @ObservationIgnored private var restored: Set<String> = []
    @ObservationIgnored private var triedStremio = false
    private static let file = "harbor-sync.json"

    init() {
        state = Files.load(State.self, Self.file) ?? State()
        // An older version did not keep the profiles as the server has them, nor the documents this one knows.
        if state.profile != nil, state.revs[Self.rosterKey] == nil { state.rev = 0 }
        if !UserDefaults.standard.bool(forKey: "harbor.sync.sorted") {
            UserDefaults.standard.set(true, forKey: "harbor.sync.sorted")
            if state.profiles.count > 1 { sortProfiles() }
        }
    }
    /// Called at once at the start, before anything of the wrong account can be loaded again.
    func sortProfiles() {
        guard let first = state.profiles.first(where: \.isPrimary)?.id else { return }
        StremioAccount.shared.setAside()
        if state.profile != first { AddonStore.shared.copy(to: first) }
        state.sorting = Sorting()
        // The whole watch documents are needed, not only what is new.
        state.rev = 0
        save()
    }
    private func sortLibraries() async throws {
        guard var s = state.sorting, let me = state.profile else { return }
        if s.titles == nil {
            let first = state.profiles.first(where: \.isPrimary)?.id ?? me
            if let found = try await StremioAccount.shared.askAside() {
                var rows: [[String: Any]] = []
                do { rows = try await HarborAccount.shared.call("POST", "/identity/api/stremio/sessions/read", [:])["sessions"] as? [[String: Any]] ?? [] } catch is HarborAccount.Refused {}
                s.owners = rows.filter { $0["userId"] as? String == found.user }.compactMap { $0["profile"] as? String }
                s.titles = Array(found.titles)
                if s.owners.isEmpty { s.owners = [first] }
                StremioAccount.shared.give(asideTo: s.owners, active: me)
            } else {
                // Signed out since: what the first profile has is the best guess.
                s.owners = [first]
                s.titles = Array(Library.shared.ids(of: first, active: me))
                StremioAccount.shared.give(asideTo: [], active: me)
            }
        }
        if !s.owners.contains(me), s.done.insert(me).inserted {
            let mine = Set(state.edits.filter { $0.section == .watchstate }.map(\.key))
            // What was watched here and is still waiting to be sent belongs to this profile.
            let own = Set(mine.compactMap { $0.split(separator: "/", maxSplits: 1).last.map { String($0.prefix { $0 != "|" }) } })
            Library.shared.forget(Set(s.titles ?? []).subtracting(own))
            if let d = document(.watchstate) { Library.shared.adopt(WatchDoc(d, old: [:]), except: mine) }
        }
        let left = state.profiles.contains { !s.owners.contains($0.id) && !s.done.contains($0.id) }
        state.sorting = left ? s : nil
        save()
    }
    private func save() { Files.save(state, Self.file) }

    // MARK: Changes on this phone

    func put(_ s: Section, _ key: String, _ value: [String: Any]?) {
        // Without an account there is nobody to send it to; an account that is added later starts from its own data.
        guard HarborAccount.shared.isSignedIn, state.profile == nil || sections.contains(s) else { return }
        let data = value.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        if value != nil, data == nil { return }
        state.edits.removeAll { $0.section == s && $0.key == key }
        state.edits.append(Edit(section: s, key: key, value: data, at: Date().timeIntervalSince1970 * 1000))
        save()
        guard timer == nil else { return }
        // Several changes travel together, so the radio wakes up once.
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.timer = nil
            await self?.sync(force: true)
        }
    }

    func edited(_ s: Section, _ key: String) {
        switch s {
        case .manga:
            let shelf = MangaShelf.shared
            guard var p = shelf.progress[key].map(Self.object) else { return }
            p["cover"] = Self.portableImage(p["cover"])
            put(.manga, key, ["p": p, "r": Array(shelf.read[key] ?? []).sorted()])
        case .mangafav:
            if key.hasPrefix("b:") {
                guard var b = MangaShelf.shared.marks[String(key.dropFirst(2))].map(Self.object) else { return put(s, key, nil) }
                b["cover"] = Self.portableImage(b["cover"])
                return put(s, key, ["b": b])
            }
            guard var f = MangaShelf.shared.favorites[String(key.dropFirst(2))].map(Self.object) else { return put(s, key, nil) }
            f["cover"] = Self.portableImage(f["cover"])
            put(s, key, ["f": f])
        case .mangalists:
            guard let l = MangaLists.shared.lists.first(where: { $0.id == key }) else { return put(s, key, nil) }
            var o = Self.object(l)
            o["items"] = l.items.map { i in var x = Self.object(i); x["poster"] = Self.portableImage(i.poster); return x }
            o["removed"] = Array(MangaLists.shared.taken[key] ?? [])
            put(s, key, o)
        case .annotations:
            guard let cut = key.lastIndex(of: "/") else { return }
            let book = String(key[..<cut]), id = String(key[key.index(after: cut)...])
            guard Self.isShareable(book: book) else { return }
            guard let n = BookNotes.shared.notes[book]?.first(where: { $0.id == id }) else { return put(s, key, nil) }
            guard Self.isPublic(n.chapterId) else { return }
            put(s, key, Self.object(n))
        case .music:
            let shelf = MusicShelf.shared
            if key == "history" { put(s, key, ["history": shelf.history.compactMap(\.shared)]) }
            else if key.hasPrefix("like:") { put(s, key, shelf.likes.first { "like:" + $0.id == key }?.shared.map { ["like": $0] }) }
            else {
                guard let l = shelf.lists.first(where: { "list:" + $0.id == key }) else { return put(s, key, nil) }
                put(s, key, ["name": l.name, "tracks": l.tracks.compactMap(\.shared), "removed": Array(shelf.taken[l.id] ?? [])])
            }
        case .ebooks:
            let id = String(key.dropFirst(2)), shelf = BookShelf.shared
            guard Self.isShareable(book: id), let parts = Book.parts(id) else { return }
            guard let b = key.hasPrefix("1:") ? shelf.favorites[id] : shelf.saved[id] else { return put(s, key, nil) }
            var o: [String: Any] = ["id": id, "source": "source", "providerId": parts.provider, "sourceItemId": parts.item, "title": b.title,
                                    "authors": b.author.isEmpty ? [] : b.author.components(separatedBy: ", "), "description": "", "genres": [String]()]
            o["cover"] = Self.portableImage(b.cover?.absoluteString)
            put(s, key, o)
        case .ebookreader:
            guard Self.isShareable(book: key), let p = BookShelf.shared.places[key], Self.isPublic(p.chapterId) else { return }
            var resume = Self.object(p)
            let line = resume.removeValue(forKey: "line")
            let marks = (BookShelf.shared.marks[key] ?? []).filter { Self.isPublic($0.chapterId) }.map(Self.object)
            put(s, key, ["resume": resume, "line": line ?? 0, "bookmarks": marks, "unmarked": Array(BookShelf.shared.unmarked[key] ?? [])])
        case .watchstate, .ebookextensions: break
        }
    }

    func saved(_ e: LibraryEntry) {
        guard Self.isRecordId(e.id) else { return }
        var o: [String: Any] = ["id": e.id, "name": e.name, "type": e.type, "addedAt": Self.now]
        o["poster"] = Self.portableImage(e.poster)
        if e.id.hasPrefix("tt") { o["imdbId"] = e.id }
        put(.watchstate, "list/" + e.id, e.saved ? o : nil)
    }
    func played(_ e: LibraryEntry, _ v: Video, _ p: Progress) {
        guard Self.isRecordId(e.id) else { return }
        let place = Self.placeKey(e.id, v)
        if p.isFinished {
            put(.watchstate, "positions/" + place, nil)
            watched(e, v, true)
        } else {
            put(.watchstate, "positions/" + place, ["ms": (p.position * 1000).rounded(), "t": Self.now, "pct": p.fraction])
        }
        stillWatching(e)
    }
    /// The row the desktop shows under Continue Watching.
    func stillWatching(_ e: LibraryEntry) {
        guard Self.isRecordId(e.id) else { return }
        guard e.belongsInContinue || (e.current.map { !$0.isFinished } ?? false), e.lastWatched != nil else { return put(.watchstate, "watching/" + e.id, nil) }
        var o: [String: Any] = ["id": e.id, "name": e.name, "type": e.type, "source": "local", "t": (e.lastWatched ?? Date()).timeIntervalSince1970 * 1000,
                                "positionMs": ((e.current?.position ?? 0) * 1000).rounded(), "durationMs": ((e.current?.duration ?? 0) * 1000).rounded()]
        o["poster"] = Self.portableImage(e.poster)
        o["background"] = Self.portableImage(e.background)
        if let s = e.season { o["season"] = s }
        if let n = e.episode { o["episode"] = n }
        if let v = e.videoId, Self.isRecordId(v) { o["videoId"] = v }
        put(.watchstate, "watching/" + e.id, o)
    }
    func watched(_ e: LibraryEntry, _ v: Video, _ on: Bool) {
        guard Self.isRecordId(e.id) else { return }
        if let s = v.season, let n = v.episode { put(.watchstate, "overrides/\(e.id)|\(s)|\(n)", ["watched": on, "at": Self.now]) }
        else if e.type == "movie" { put(.watchstate, "movies/" + e.id, on ? ["value": e.id] : nil) }
    }

    func source(_ r: SourceRecord, removed: Bool = false) {
        let prefix = r.media == .manga ? "sources/" : "", section: Section = r.media == .manga ? .manga : .ebookextensions
        switch r.kind {
        case .html:
            guard let entry = Self.entry(r) else { return }
            put(section, prefix + r.id, removed ? nil : entry)
        case .plugin, .mangayomi:
            guard let entry = Self.entry(r), let repo = r.repo else { return }
            put(section, "\(prefix)\(r.kind.rawValue):\(r.id)", removed ? nil : entry)
            if !removed { put(section, "\(prefix)repo:\(repo)", ["kind": "repo"]) }
        }
    }
    static func entry(_ r: SourceRecord) -> [String: Any]? {
        if r.kind == .html {
            guard let config = r.config.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any],
                  portableURL(r.baseUrl), (config["headers"] as? [String: Any] ?? [:]).isEmpty,
                  (config["chapters"] as? [String: Any])?["listUrl"] == nil else { return nil }
            return ["kind": "html", "config": config]
        }
        guard portableURL(r.repo), let hash = r.hash, r.id.range(of: "^[\\w.-]{1,180}$", options: .regularExpression) != nil else { return nil }
        var o: [String: Any] = ["kind": r.kind.rawValue, "repo": r.repo ?? "", "hash": hash, "enabled": r.isOn]
        if r.media == .manga { o["hasTags"] = r.hasTags == true }
        return o
    }

    // MARK: Exchange

    func choose(_ p: Profile) async {
        guard p.id != state.profile else { return }
        // Otherwise the rest of a running video would count for the next profile.
        PlayerController.shared.close()
        while isSyncing { try? await Task.sleep(for: .milliseconds(50)) }
        if !state.edits.isEmpty {
            // What cannot be sent in a few seconds waits until this profile is used again.
            let last = Task { await sync(force: true) }
            let limit = Task { try await Task.sleep(for: .seconds(5)); last.cancel() }
            await last.value
            limit.cancel()
        }
        guard p.id != state.profile, state.profiles.contains(where: { $0.id == p.id }) else { return }
        timer?.cancel()
        timer = nil
        restoring?.cancel()
        Narrator.shared.stop()
        MusicPlayer.shared.stop()
        if let old = state.profile { state.parked = (state.parked ?? [:]).merging([old: state.edits]) { $1 } }
        state.edits = state.parked?.removeValue(forKey: p.id) ?? []
        claim(p.id)
        state.profile = p.id
        state.rev = 0
        docs = [:]
        triedStremio = false
        lastSync = nil
        error = nil
        save()
    }

    func reset() {
        timer?.cancel()
        timer = nil
        restoring?.cancel()
        ProfileLock.forget(state.profiles.map(\.id))
        if state.sorting?.titles == nil, state.sorting != nil, let me = state.profile { StremioAccount.shared.give(asideTo: [me], active: me) }
        for k in state.revs.keys { try? FileManager.default.removeItem(at: Self.docFile(k)) }
        state = State()
        docs = [:]
        restored = []
        missing = []
        error = nil
        lastSync = nil
        triedStremio = false
        save()
    }

    /// Without `force`, at most every five minutes. There is no polling in the background.
    func sync(force: Bool = false) async {
        guard HarborAccount.shared.isSignedIn, !isSyncing else { return }
        if !force, let lastSync, Date().timeIntervalSince(lastSync) < 300 { return }
        isSyncing = true
        error = nil
        timer?.cancel()
        timer = nil
        defer { isSyncing = false; save() }
        do {
            try await pull()
            try await sortLibraries()
            try await push()
            lastSync = Date()
            await AddonStore.shared.start()
            await restoreStremio()
        } catch { self.error = error.localizedDescription }
    }

    /// Sends what is waiting while iOS still lets the app run.
    func flush() {
        guard HarborAccount.shared.isSignedIn, !state.edits.isEmpty else { return }
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(id) }
        Task {
            await sync(force: true)
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private var isPrimary: Bool { profile?.isPrimary == true }
    /// Only the first profile carries what the desktop keeps once for the whole device.
    private var sections: [Section] { Section.allCases.filter { isPrimary || ($0 != .ebooks && $0 != .ebookextensions) } }
    /// Linked profiles share their lists, which the first of them keeps (src/lib/layout-sync/owner.ts).
    static func owner(_ id: String, in all: [Profile]) -> String {
        guard all.first(where: { $0.id == id })?.isLinked == true else { return id }
        return (all.first { $0.isLinked && $0.isPrimary } ?? all.first(where: \.isLinked))?.id ?? id
    }
    private func key(_ s: Section) -> String {
        let id = state.profile ?? ""
        return "\(s == .mangalists ? Self.owner(id, in: state.profiles) : id):\(s.rawValue)"
    }

    private func pull() async throws {
        let o = try await HarborAccount.shared.call("GET", "/sync/v1/state" + (state.rev > 0 ? "?since=\(state.rev)" : ""))
        // A page of a hotel network also answers 200; only a list of documents is an answer.
        guard let list = o["docs"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        var fresh: [String: (rev: Int, value: Any?)] = [:]
        var isNew = false
        for d in list { if let k = d["key"] as? String, let r = d["rev"] as? Int { fresh[k] = (r, d["value"]) } }

        if let f = fresh[Self.rosterKey], let value = f.value as? [String: Any], let roster = value["profiles"] as? [[String: Any]] {
            store(Self.rosterKey, value, f.rev)
            state.profiles = Self.roster(roster)
            if profile == nil {
                // The profile was deleted on another device.
                let wasDeleted = state.profile != nil
                state.profile = (state.profiles.first(where: \.isPrimary) ?? state.profiles.first)?.id
                state.edits = []
                if let id = state.profile { isNew = claim(id) }
                if wasDeleted { ProfileGate.shared.require() }
            } else if let id = state.profile { claimLists(id) }
        }
        guard state.profile != nil else { throw HarborAccount.Refused(status: 0, code: "", message: "This account has no profiles yet. Open Harbor on your computer once and sign in there.") }

        for s in sections {
            guard let f = fresh[key(s)], state.revs[key(s)] != f.rev, let value = f.value as? [String: Any] else { continue }
            take(s, value, f.rev)
        }
        let owner = profile?.isLinked == true ? state.profiles.first(where: \.isPrimary)?.id : state.profile
        for id in [owner, state.profile] {
            guard let id, let fields = (fresh["\(id):prefs.shared"]?.value as? [String: Any])?["fields"] as? [String: Any] else { continue }
            for k in ServiceKey.allCases where k.value.isEmpty { if let v = fields[k.rawValue] as? String, !v.isEmpty { k.value = v } }
        }
        state.rev = o["rev"] as? Int ?? state.rev
        if isNew { offerLocal() }
    }

    static let slot = "harbor.sync.slot"
    /// Makes the data on this phone that of the given profile. True if it belonged to nobody yet.
    @discardableResult private func claim(_ id: String) -> Bool {
        let was = UserDefaults.standard.string(forKey: Self.slot)
        UserDefaults.standard.set(id, forKey: Self.slot)
        claimLists(id)
        guard let was else { return true }
        if was != id {
            Library.shared.swap(from: was, to: id)
            MangaShelf.shared.swap(from: was, to: id)
            BookShelf.shared.swap(from: was, to: id)
            BookNotes.shared.swap(from: was, to: id)
            MusicShelf.shared.swap(from: was, to: id)
            AddonStore.shared.swap(from: was, to: id)
            StremioAccount.shared.swap(from: was, to: id)
        }
        return false
    }
    private func claimLists(_ id: String) {
        let d = UserDefaults.standard, slot = "harbor.sync.lists", owner = Self.owner(id, in: state.profiles)
        if let was = d.string(forKey: slot), was != owner { MangaLists.shared.swap(from: was, to: owner) }
        d.set(owner, forKey: slot)
    }
    /// What was collected on this phone before the user signed in. The account's own records are never replaced.
    private func offerLocal() {
        let manga = Self.items(document(.manga) ?? [:]), loved = Self.items(document(.mangafav) ?? [:]), books = Self.items(document(.ebooks) ?? [:])
        for id in Set(MangaShelf.shared.progress.keys) where manga[id] == nil { edited(.manga, id) }
        for id in MangaShelf.shared.favorites.keys where loved["f:" + id] == nil { edited(.mangafav, "f:" + id) }
        for id in BookShelf.shared.saved.keys where books["0:" + id] == nil { edited(.ebooks, "0:" + id) }
        for id in BookShelf.shared.favorites.keys where books["1:" + id] == nil { edited(.ebooks, "1:" + id) }
        for id in BookShelf.shared.places.keys { edited(.ebookreader, id) }
        let songs = Self.items(document(.music) ?? [:]), lists = Self.items(document(.mangalists) ?? [:])
        for id in MangaShelf.shared.marks.keys where loved["b:" + id] == nil { edited(.mangafav, "b:" + id) }
        for l in MangaLists.shared.lists where lists[l.id] == nil { edited(.mangalists, l.id) }
        for (book, notes) in BookNotes.shared.notes { for n in notes { edited(.annotations, book + "/" + n.id) } }
        for t in MusicShelf.shared.likes where songs["like:" + t.id] == nil { edited(.music, "like:" + t.id) }
        for l in MusicShelf.shared.lists where songs["list:" + l.id] == nil { edited(.music, "list:" + l.id) }
        for r in SourceStore.shared.records { source(r) }
        // A Stremio account carries these to the desktop already.
        guard !StremioAccount.shared.isSignedIn, let watch = document(.watchstate) else { return }
        func has(_ kind: String, _ id: String) -> Bool { ((Self.items(watch)[kind] as? [String: Any])?["rows"] as? [String: Any])?[id] != nil }
        for e in Library.shared.entries.values {
            if e.saved, !has("list", e.id) { saved(e) }
            if e.belongsInContinue, !has("watching", e.id) { stillWatching(e) }
        }
    }

    private func push() async throws {
        for _ in 0..<3 {
            var writes: [[String: Any]] = []
            var sent: [Section: Double] = [:]
            for s in sections {
                let mine = state.edits.filter { $0.section == s }
                guard !mine.isEmpty else { continue }
                let old = document(s)
                guard let next = Self.apply(mine, to: old, s) else {
                    // The desktop has to set this document up first; the changes wait.
                    continue
                }
                if let old, NSDictionary(dictionary: old).isEqual(to: next) {
                    state.edits.removeAll { $0.section == s }
                    continue
                }
                sent[s] = mine.map(\.at).max()
                writes.append(["key": key(s), "baseRev": state.revs[key(s)] ?? 0, "value": next])
            }
            guard !writes.isEmpty else { return }
            var refused = false
            // One document at a time, so one the server does not accept cannot hold up the others.
            for w in writes {
                guard let name = w["key"] as? String, let s = sections.first(where: { key($0) == name }), let value = w["value"] as? [String: Any] else { continue }
                do {
                    let o = try await HarborAccount.shared.call("POST", "/sync/v1/push", ["writes": [w]])
                    guard let r = (o["results"] as? [[String: Any]])?.first else { throw URLError(.cannotParseResponse) }
                    if r["ok"] as? Bool == true, let rev = r["rev"] as? Int {
                        store(s, value, rev)
                        // An edit made while the request ran stays.
                        state.edits.removeAll { $0.section == s && $0.at <= sent[s] ?? 0 }
                    } else if let c = r["current"] as? [String: Any], let rev = c["rev"] as? Int, let v = c["value"] as? [String: Any] {
                        take(s, v, rev)
                        refused = true
                    }
                } catch let e as HarborAccount.Refused where e.status == 413 || e.status == 422 {
                    // The same bytes would be refused forever.
                    state.edits.removeAll { $0.section == s && $0.at <= sent[s] ?? 0 }
                    error = "Some changes could not be saved to your Harbor account."
                }
            }
            save()
            if !refused { return }
        }
    }

    // MARK: Documents

    private static func docFile(_ key: String) -> URL { Files.support.appending(path: "sync-\(SourceStore.hash(key).prefix(24)).json") }
    private func document(_ s: Section) -> [String: Any]? { document(key(s)) }
    private func document(_ k: String) -> [String: Any]? {
        if let d = docs[k] { return d }
        guard state.revs[k] != nil, let d = try? Data(contentsOf: Self.docFile(k)),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        docs[k] = o
        return o
    }
    private func store(_ s: Section, _ value: [String: Any], _ rev: Int) { store(key(s), value, rev) }
    private func store(_ k: String, _ value: [String: Any], _ rev: Int) {
        docs[k] = value
        if let d = try? JSONSerialization.data(withJSONObject: value) {
            try? d.write(to: Self.docFile(k), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        state.revs[k] = rev
    }
    /// Keeps the server's document and shows its records in the app, except those changed here and not yet sent.
    private func take(_ s: Section, _ value: [String: Any], _ rev: Int) {
        let old = document(s) ?? [:]
        store(s, value, rev)
        let mine = Set(state.edits.filter { $0.section == s }.map(\.key))
        switch s {
        case .watchstate: Library.shared.adopt(WatchDoc(value, old: old), except: mine)
        case .manga:
            let (progress, read) = Self.manga(value, except: mine)
            MangaShelf.shared.adopt(progress: progress, read: read)
            if isPrimary { restore(.manga, value["sources"] as? [String: Any] ?? [:], old["sources"] as? [String: Any] ?? [:]) }
        case .mangafav:
            let now = Self.items(value)
            let list = now.filter { !mine.contains($0.key) }.compactMap { k, v -> MangaFavorite? in
                guard k.hasPrefix("f:"), var f = Self.decode(MangaFavorite.self, (v as? [String: Any])?["f"]) else { return nil }
                if let s = MangaID.split(f.id, f.sourceId) { f.id = s.id; f.sourceId = s.source }
                return f
            }
            let gone = Self.removed(value, old).filter { $0.hasPrefix("f:") && !mine.contains($0) }.map { String($0.dropFirst(2)) }
            MangaShelf.shared.adopt(favorites: list, removed: Set(gone))
            let marks = now.filter { $0.key.hasPrefix("b:") && !mine.contains($0.key) }.compactMap { _, v -> MangaMark? in
                guard var b = Self.decode(MangaMark.self, (v as? [String: Any])?["b"]) else { return nil }
                if let s = MangaID.split(b.mangaId, b.sourceId) {
                    b.mangaId = s.id
                    b.sourceId = s.source
                    if b.chapterId.hasPrefix(s.source + "::") { b.chapterId.removeFirst(s.source.count + 2) }
                }
                return b
            }
            MangaShelf.shared.adopt(marks: marks, removed: Set(Self.removed(value, old).filter { $0.hasPrefix("b:") && !mine.contains($0) }.map { String($0.dropFirst(2)) }))
        case .mangalists:
            let list = Self.items(value).filter { !mine.contains($0.key) }.compactMap { Self.decode(MangaList.self, $0.value) }
            MangaLists.shared.adopt(list, removed: Self.removed(value, old).subtracting(mine))
        case .annotations:
            for (book, g) in Self.items(value) {
                let rows = (g as? [String: Any])?["rows"] as? [String: Any] ?? [:]
                let was = (Self.items(old)[book] as? [String: Any])?["rows"] as? [String: Any] ?? [:]
                let list = rows.filter { !mine.contains(book + "/" + $0.key) }.compactMap { Self.decode(BookNote.self, $0.value) }
                let gone = value["partial"] as? Bool == true ? [] : Set(was.keys).subtracting(rows.keys).filter { !mine.contains(book + "/" + $0) }
                BookNotes.shared.adopt(book, list, removed: Set(gone))
            }
        case .music:
            var likes: [Song] = [], lists: [SongList] = [], history: [Song]?
            for (k, v) in Self.items(value) where !mine.contains(k) {
                guard let o = v as? [String: Any] else { continue }
                if k.hasPrefix("like:"), let t = Self.decode(Song.self, o["like"]) { likes.append(t) }
                if k.hasPrefix("list:"), let name = o["name"] as? String {
                    lists.append(SongList(id: String(k.dropFirst(5)), name: name, tracks: (o["tracks"] as? [Any] ?? []).compactMap { Self.decode(Song.self, $0) }))
                }
                if k == "history" { history = (o["history"] as? [Any] ?? []).compactMap { Self.decode(Song.self, $0) } }
            }
            MusicShelf.shared.adopt(likes: likes, lists: lists, history: history, removed: Self.removed(value, old).subtracting(mine))
        case .ebooks:
            for (prefix, adopt) in [("0:", BookShelf.shared.adopt(books:removed:)), ("1:", BookShelf.shared.adopt(favorites:removed:))] {
                let list = Self.items(value).filter { $0.key.hasPrefix(prefix) && !mine.contains($0.key) }.compactMap { Self.book($0.value) }
                let gone = Self.removed(value, old).filter { $0.hasPrefix(prefix) && !mine.contains($0) }.map { String($0.dropFirst(2)) }
                adopt(list, Set(gone))
            }
        case .ebookreader:
            var places: [String: BookPlace] = [:], marks: [String: [BookMark]] = [:]
            for (id, v) in Self.items(value) where !mine.contains(id) {
                guard let o = v as? [String: Any] else { continue }
                marks[id] = (o["bookmarks"] as? [Any] ?? []).compactMap { Self.decode(BookMark.self, $0) }
                guard var p = Self.decode(BookPlace.self, o["resume"]) else { continue }
                p.line = o["line"] as? Int
                places[id] = p
            }
            BookShelf.shared.adopt(places: places)
            BookShelf.shared.adopt(marks: marks)
        case .ebookextensions: restore(.ebook, value, old)
        }
    }

    nonisolated static func items(_ doc: [String: Any]) -> [String: Any] { doc["items"] as? [String: Any] ?? [:] }
    /// Records that were deleted elsewhere. A partial document only left some out.
    static func removed(_ new: [String: Any], _ old: [String: Any]) -> Set<String> {
        new["partial"] as? Bool == true ? [] : Set(items(old).keys).subtracting(items(new).keys)
    }

    static func manga(_ doc: [String: Any], except: Set<String>) -> ([MangaProgress], [String: Set<String>]) {
        var progress: [MangaProgress] = [], read: [String: Set<String>] = [:]
        for (id, v) in items(doc) where !except.contains(id) {
            guard let o = v as? [String: Any] else { continue }
            var plain = id, prefix = ""
            if var p = decode(MangaProgress.self, o["p"]) {
                if let s = MangaID.split(p.id, p.sourceId) {
                    prefix = s.source + "::"
                    p.id = s.id
                    p.sourceId = s.source
                    if p.chapterId.hasPrefix(prefix) { p.chapterId.removeFirst(prefix.count) }
                }
                plain = p.id
                progress.append(p)
            } else if let s = MangaID.split(id, "") { plain = s.id; prefix = s.source + "::" }
            read[plain, default: []].formUnion((o["r"] as? [String] ?? []).map { !prefix.isEmpty && $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0 })
        }
        return (progress, read)
    }
    static func book(_ v: Any) -> Book? {
        guard let o = v as? [String: Any], let id = o["id"] as? String, let title = o["title"] as? String else { return nil }
        return Book(id: id, title: title, author: (o["authors"] as? [String] ?? []).joined(separator: ", "), cover: (o["cover"] as? String).flatMap(URL.init(string:)))
    }

    /// The server's document with this phone's changes in it; nil if there is no document this app may start.
    static func apply(_ edits: [Edit], to old: [String: Any]?, _ s: Section) -> [String: Any]? {
        // The desktop ties the watch document to a Stremio user when it creates it, and refuses one tied to another.
        if old == nil, s == .watchstate { return nil }
        var doc = old ?? ["v": 1, "items": [String: Any]()]
        for e in edits {
            let value = e.value.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            if s == .watchstate {
                let cut = e.key.split(separator: "/", maxSplits: 1).map(String.init)
                guard cut.count == 2 else { continue }
                var all = items(doc)
                var group = all[cut[0]] as? [String: Any] ?? ["kind": cut[0]]
                var rows = group["rows"] as? [String: Any] ?? [:]
                rows[cut[1]] = merged(rows[cut[1]], value, at: e.at)
                group["rows"] = rows
                all[cut[0]] = group
                doc["items"] = all
            } else if s == .annotations {
                guard let cut = e.key.lastIndex(of: "/") else { continue }
                let book = String(e.key[..<cut]), id = String(e.key[e.key.index(after: cut)...])
                var all = items(doc)
                // A book without notes keeps its group: the desktop takes a missing one for one it does not know yet.
                guard value != nil || all[book] != nil else { continue }
                var group = all[book] as? [String: Any] ?? ["kind": book]
                var rows = group["rows"] as? [String: Any] ?? [:]
                rows[id] = value.map { (rows[id] as? [String: Any] ?? [:]).merging($0) { $1 } }
                group["rows"] = rows
                all[book] = group
                doc["items"] = all
            } else if s == .manga, e.key.hasPrefix("sources/") {
                var sources = doc["sources"] as? [String: Any] ?? ["v": 1]
                var all = items(sources)
                all[String(e.key.dropFirst(8))] = value
                sources["items"] = all
                doc["sources"] = sources
            } else {
                var all = items(doc)
                if s == .manga, let value { let (k, v) = mangaRecord(e.key, value, all); all[k] = v }
                else if s == .ebookreader, var value {
                    let was = all[e.key] as? [String: Any]
                    let gone = Set(value.removeValue(forKey: "unmarked") as? [String] ?? [])
                    let theirs = (was?["bookmarks"] as? [[String: Any]] ?? []).filter { !gone.contains($0["id"] as? String ?? "") }
                    let known = Set(theirs.compactMap { $0["id"] as? String })
                    value["bookmarks"] = theirs + (value["bookmarks"] as? [[String: Any]] ?? []).filter { !known.contains($0["id"] as? String ?? "") }
                    if let was, newest(was["resume"]) > newest(value["resume"]) { value["resume"] = was["resume"]; value["line"] = was["line"] }
                    all[e.key] = value
                } else if s == .mangalists || s == .music, let value { all[e.key] = joined(all[e.key] as? [String: Any], value, s == .music ? "tracks" : "items") }
                else { all[e.key] = value }
                doc["items"] = all
            }
        }
        return doc
    }
    /// A list with what this phone put in and took out; everything else in it stays as the account has it.
    private static func joined(_ was: [String: Any]?, _ new: [String: Any], _ name: String) -> [String: Any] {
        var new = new
        let gone = Set(new.removeValue(forKey: "removed") as? [String] ?? [])
        if let mine = new["history"] as? [[String: Any]] {
            let known = Set(mine.compactMap { $0["id"] as? String })
            let theirs = (was?["history"] as? [[String: Any]] ?? []).filter { !known.contains($0["id"] as? String ?? "") }
            return (was ?? [:]).merging(["history": Array((mine + theirs).prefix(50))]) { $1 }
        }
        guard let mine = new[name] as? [[String: Any]] else { return new }
        let theirs = was?[name] as? [[String: Any]] ?? []
        let old = Dictionary(theirs.compactMap { x in (x["id"] as? String).map { ($0, x) } }) { a, _ in a }
        let known = Set(mine.compactMap { $0["id"] as? String })
        new[name] = mine.map { x in (old[x["id"] as? String ?? ""] ?? [:]).merging(x) { $1 } }
            + theirs.filter { let id = $0["id"] as? String ?? ""; return !known.contains(id) && !gone.contains(id) }
        return (was ?? [:]).merging(new) { $1 }
    }
    /// A record the desktop changed after this edit wins; its fields that this app does not know stay.
    private static func merged(_ was: Any?, _ new: [String: Any]?, at: Double) -> Any? {
        if let new, new.count == 1, let value = new["value"] { return value }
        guard let old = was as? [String: Any] else { return new }
        let stamp = ((old["at"] ?? old["t"] ?? old["addedAt"]) as? NSNumber)?.doubleValue ?? 0
        if stamp > at { return old }
        guard let new else { return nil }
        return old.merging(new) { $1 }
    }
    private static func newest(_ v: Any?) -> Double { ((v as? [String: Any])?["updatedAt"] as? NSNumber)?.doubleValue ?? 0 }
    /// Titles that were opened from the desktop's "All sources" are kept under a longer id there.
    private static func mangaRecord(_ key: String, _ value: [String: Any], _ all: [String: Any]) -> (String, [String: Any]) {
        var p = value["p"] as? [String: Any] ?? [:]
        var read = value["r"] as? [String] ?? []
        var id = key
        let prefix = (p["sourceId"] as? String ?? "") + "::"
        if all[key] == nil, let was = all[prefix + key] as? [String: Any] {
            id = prefix + key
            let old = was["p"] as? [String: Any]
            p["id"] = id
            p["sourceId"] = old?["sourceId"]
            if (old?["chapterId"] as? String)?.hasPrefix(prefix) == true || (was["r"] as? [String])?.first?.hasPrefix(prefix) == true {
                p["chapterId"] = prefix + (p["chapterId"] as? String ?? "")
                read = read.map { prefix + $0 }
            }
        }
        let was = all[id] as? [String: Any] ?? [:]
        let known = was["r"] as? [String] ?? []
        var out = was
        if newest(was["p"]) <= newest(p) { out["p"] = p }
        out["r"] = known + read.filter { !Set(known).contains($0) }
        return (id, out)
    }

    // MARK: Profiles

    static let rosterKey = "account:profiles"
    /// Changes the account's profiles. Needs the server, since every device has to agree on them.
    func editProfiles(_ change: ([[String: Any]]) -> [[String: Any]]) async throws {
        while isSyncing { try? await Task.sleep(for: .milliseconds(50)) }
        guard var doc = document(Self.rosterKey) else { throw HarborAccount.Refused(status: 0, code: "", message: "The profiles are not loaded yet. Sync and try again.") }
        isSyncing = true
        defer { isSyncing = false; save() }
        for _ in 0..<4 {
            var next = doc
            next["profiles"] = change(doc["profiles"] as? [[String: Any]] ?? [])
            let o = try await HarborAccount.shared.call("POST", "/sync/v1/push", ["writes": [["key": Self.rosterKey, "baseRev": state.revs[Self.rosterKey] ?? 0, "value": next] as [String: Any]]])
            guard let r = (o["results"] as? [[String: Any]])?.first else { throw URLError(.cannotParseResponse) }
            if r["ok"] as? Bool == true, let rev = r["rev"] as? Int { doc = next; store(Self.rosterKey, doc, rev) }
            else if let c = r["current"] as? [String: Any], let rev = c["rev"] as? Int, let v = c["value"] as? [String: Any] { doc = v; store(Self.rosterKey, v, rev) }
            else { break }
            state.profiles = Self.roster(doc["profiles"] as? [[String: Any]] ?? [])
            if r["ok"] as? Bool == true { return }
        }
        throw HarborAccount.Refused(status: 409, code: "", message: "The profiles could not be saved. Try again.")
    }

    // MARK: Sources and Stremio

    private func restore(_ media: SourceRecord.Media, _ doc: [String: Any], _ old: [String: Any]) {
        let all = Self.items(doc), gone = Self.removed(doc, old)
        let store = SourceStore.shared
        let mine = Set(state.edits.map(\.key))
        func recordKey(_ r: SourceRecord) -> String { r.kind == .html ? r.id : "\(r.kind.rawValue):\(r.id)" }
        for r in store.records where r.media == media && gone.contains(recordKey(r)) { store.remove(r, share: false) }
        let previous = restoring
        restoring = Task {
            await previous?.value
            var lists: [String: SourceListing] = [:]
            for (k, v) in all.sorted(by: { $0.key < $1.key }) {
                guard !Task.isCancelled, let e = v as? [String: Any], let kind = e["kind"] as? String,
                      !mine.contains(k), !mine.contains("sources/" + k) else { continue }
                switch kind {
                case "suwayomi":
                    if Suwayomi.saved == nil, let b = e["baseUrl"] as? String, Self.portableURL(b) { Suwayomi.save(Suwayomi(base: b)) }
                case "html":
                    guard store.record(media, k) == nil, let c = e["config"], let d = try? JSONSerialization.data(withJSONObject: c),
                          let text = String(data: d, encoding: .utf8) else { continue }
                    if let r = try? await SourceEngine.shared.call(SourceRecord.self, "site", media, text), r.id == k { store.add(r, share: false) }
                case "plugin", "mangayomi":
                    let id = String(k.dropFirst(kind.count + 1))
                    guard let repo = e["repo"] as? String, let hash = e["hash"] as? String, Self.portableURL(repo) else { continue }
                    let on = e["enabled"] as? Bool ?? true
                    if let have = store.record(media, id), have.hash == hash || have.repo != repo {
                        if have.repo == repo, have.isOn != on { store.setOn(have, on, share: false) }
                        continue
                    }
                    guard restored.insert("\(media.rawValue)|\(k)|\(hash)").inserted else { continue }
                    do {
                        if lists[repo] == nil { lists[repo] = try await store.browse(media, repo) }
                        guard let offer = lists[repo]?.offers.first(where: { $0.id == id }) else { throw SourceEngine.Failure(message: "\(id) is no longer in its repository.") }
                        try await store.install(media, offer, repo: repo, expected: hash, share: false)
                        if !on, let r = store.record(media, id) { store.setOn(r, false, share: false) }
                    } catch { missing.append(error.localizedDescription) }
                default: break
                }
            }
        }
    }
    /// For the tests.
    func settled() async { await restoring?.value }

    /// The desktop can share its Stremio session with the account, which saves the user a second sign-in.
    private func restoreStremio() async {
        if StremioAccount.shared.isSignedIn { try? await StremioAccount.shared.sync() }
        guard !triedStremio, !StremioAccount.shared.isSignedIn, let id = state.profile else { return }
        triedStremio = true
        guard let o = try? await HarborAccount.shared.call("POST", "/identity/api/stremio/sessions/read", [:]), id == state.profile else { return }
        guard o["on"] as? Bool != false, let mine = (o["sessions"] as? [[String: Any]])?.first(where: { $0["profile"] as? String == id }),
              let key = mine["authKey"] as? String else {
            // Without a Stremio account of its own a profile starts with the add-ons of the first one, as on the desktop.
            if let first = state.profiles.first(where: \.isPrimary)?.id, first != id { AddonStore.shared.borrow(from: first) }
            return
        }
        try? await StremioAccount.shared.adopt(session: key)
    }

    // MARK: Rules of the desktop

    static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }
    static func object<T: Encodable>(_ v: T) -> [String: Any] {
        (try? JSONEncoder().encode(v)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    }
    static func decode<T: Decodable>(_ type: T.Type, _ v: Any?) -> T? {
        guard let v, JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    static func roster(_ rows: [[String: Any]]) -> [Profile] {
        rows.compactMap { r in
            guard let id = r["syncId"] as? String, r["deletedAt"] == nil || r["deletedAt"] is NSNull else { return nil }
            let kid = (r["kid"] as? [String: Any]).map { Kid(age: ($0["age"] as? NSNumber)?.intValue ?? 7, curfewMinutes: ($0["curfewMinutes"] as? NSNumber)?.intValue) }
            return Profile(id: id, name: r["name"] as? String ?? "Profile", isPrimary: r["isPrimary"] as? Bool ?? false, isLinked: r["settingsLinked"] as? Bool ?? true,
                           avatar: r["avatar"] as? String, color: r["color"] as? String, kid: kid,
                           lockedTabs: (r["lockedTabs"] as? [String: Any])?.compactMapValues { $0 as? Bool })
        }
    }
    static func placeKey(_ id: String, _ v: Video) -> String {
        guard let s = v.season, let e = v.episode else { return id }
        return "\(id)|s\(s)e\(e)"
    }
    /// An address the account may hold: no home network, no keys (src/lib/layout-sync/portable-image.ts).
    nonisolated static func portableImage(_ v: Any?) -> String? {
        guard let s = v as? String, s.count <= 600, let u = URLComponents(string: s), u.scheme == "https", u.user == nil, u.password == nil, u.query == nil,
              let h = u.host?.lowercased(), h.range(of: "\\.[a-z]{2,}$", options: .regularExpression) != nil,
              h.range(of: "\\.(local|lan|home|internal)$|ratingposterdb|top-?posters|openposterdb", options: .regularExpression) == nil else { return nil }
        return s
    }
    static func portableURL(_ s: String?) -> Bool { portableImage(s) != nil && s?.contains("#") == false }
    static func isRecordId(_ s: String) -> Bool {
        !s.isEmpty && s.utf16.count <= 250 && s.range(of: "[/\\\\?#@\\p{Cc}]|%[a-fA-F0-9]{2}|^(local|file|content|playback-private|rom|custom):", options: [.regularExpression, .caseInsensitive]) == nil
    }
    static func isPublic(_ s: String) -> Bool {
        if s.isEmpty || s.utf16.count > 1024 { return false }
        if s.lowercased().hasPrefix("https:") { return portableURL(s) }
        return s.range(of: "[\\\\?#@]|://|file:|^local:|^[a-z]:/|^//|^/(home|users|storage|sdcard|mnt|var|data)/|%[a-f0-9]{2}", options: [.regularExpression, .caseInsensitive]) == nil
    }
    static func isShareable(book id: String) -> Bool {
        guard id.utf16.count <= 235, let p = Book.parts(id), p.provider.range(of: "^[\\w:.-]+$", options: .regularExpression) != nil else { return false }
        return isPublic(p.provider) && isPublic(p.item)
    }
}

/// What the desktop's watch document says, in this app's terms.
struct WatchDoc {
    struct Mark { var id: String; var season: Int?; var episode: Int?; var on: Bool; var at: Double }
    struct Place { var id: String; var season: Int?; var episode: Int?; var progress: Progress }
    var saved: [LibraryEntry] = []
    var unsaved: Set<String> = []
    var watching: [LibraryEntry] = []
    var stopped: Set<String> = []
    var places: [Place] = []
    var marks: [Mark] = []

    init(_ doc: [String: Any], old: [String: Any]) {
        func rows(_ kind: String, _ d: [String: Any]) -> [String: Any] { (HarborSync.items(d)[kind] as? [String: Any])?["rows"] as? [String: Any] ?? [:] }
        func gone(_ kind: String) -> Set<String> {
            doc["partial"] as? Bool == true || HarborSync.items(doc)[kind] == nil ? [] : Set(rows(kind, old).keys).subtracting(rows(kind, doc).keys)
        }
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func date(_ v: Any?) -> Date { Date(timeIntervalSince1970: (number(v) ?? 0) / 1000) }
        func entry(_ v: Any) -> (LibraryEntry, [String: Any])? {
            guard let o = v as? [String: Any], let id = o["id"] as? String, let name = o["name"] as? String else { return nil }
            var e = LibraryEntry(id: id, type: o["type"] as? String ?? "movie", name: name)
            e.poster = o["poster"] as? String
            e.background = o["background"] as? String
            return (e, o)
        }
        for v in rows("list", doc).values {
            guard var (e, o) = entry(v) else { continue }
            e.saved = true
            e.modified = date(o["addedAt"])
            saved.append(e)
        }
        unsaved = gone("list")
        for v in rows("watching", doc).values {
            guard var (e, o) = entry(v) else { continue }
            e.lastWatched = date(o["t"])
            e.season = number(o["season"]).map { Int($0) }
            e.episode = number(o["episode"]).map { Int($0) }
            let video = o["videoId"] as? String ?? Self.videoId(e.id, e.season, e.episode)
            e.videoId = video
            if let ms = number(o["positionMs"]), ms > 0, let length = number(o["durationMs"]), length > 0 {
                e.progress[video] = Progress(position: ms / 1000, duration: length / 1000, at: date(o["t"]))
            }
            watching.append(e)
        }
        stopped = gone("watching")
        for (k, v) in rows("positions", doc) {
            // Without the length of the video a position cannot be shown.
            guard let o = v as? [String: Any], let ms = number(o["ms"]), let part = number(o["pct"]), part > 0.001, part <= 1 else { continue }
            let (id, s, n) = Self.split(k)
            places.append(Place(id: id, season: s, episode: n, progress: Progress(position: ms / 1000, duration: ms / 1000 / part, at: date(o["t"]))))
        }
        for (k, v) in rows("overrides", doc) {
            let p = k.components(separatedBy: "|")
            guard p.count == 3, let s = Int(p[1]), let n = Int(p[2]), let o = v as? [String: Any], let on = o["watched"] as? Bool else { continue }
            marks.append(Mark(id: p[0], season: s, episode: n, on: on, at: number(o["at"]) ?? 0))
        }
        for k in rows("movies", doc).keys { marks.append(Mark(id: k, on: true, at: 0)) }
        for k in gone("movies") { marks.append(Mark(id: k, on: false, at: 0)) }
    }

    static func split(_ key: String) -> (String, Int?, Int?) {
        guard let r = key.range(of: "\\|s\\d+e\\d+$", options: .regularExpression) else { return (key, nil, nil) }
        let n = key[r].dropFirst(2).split(separator: "e").compactMap { Int($0) }
        return (String(key[..<r.lowerBound]), n.first, n.last)
    }
    static func videoId(_ id: String, _ season: Int?, _ episode: Int?) -> String {
        guard let episode else { return id }
        if id.hasPrefix("tt") || id.hasPrefix("tmdb:") { return "\(id):\(season ?? 1):\(episode)" }
        return "\(id):\(episode)"
    }
}
