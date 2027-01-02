import CryptoKit
import Foundation
import Observation

/// PINs of profiles, hashed as the desktop does (src/lib/profile-password.ts). Harbor keeps them out of the account on
/// purpose, so each device has its own. Like there, they are kept in the app's settings and not in the keychain, which
/// would remember a forgotten PIN even after the app was deleted.
enum ProfileLock {
    enum Kind: String { case profile, parent }
    static func hash(_ pin: String) -> String {
        SHA256.hash(data: Data("harbor-profile-v1|\(pin)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func key(_ k: Kind, _ id: String) -> String { "pin.\(k.rawValue).\(id)" }
    static func isSet(_ k: Kind, _ id: String) -> Bool { UserDefaults.standard.string(forKey: key(k, id)) != nil }
    static func set(_ pin: String?, _ k: Kind, _ id: String) { UserDefaults.standard.set(pin.map(hash), forKey: key(k, id)) }
    static func opens(_ pin: String, _ k: Kind, _ id: String) -> Bool { UserDefaults.standard.string(forKey: key(k, id)) == hash(pin) }
    static func forget(_ ids: [String]) { for id in ids { set(nil, .profile, id); set(nil, .parent, id) } }
}

/// What the active profile may see.
@MainActor
enum Access {
    static var profile: HarborSync.Profile? { HarborSync.shared.profile }
    static var isKid: Bool { profile?.kid != nil }
    static func allows(_ i: MenuItem) -> Bool {
        if let r = i.route { return allows(r) }
        return allows(i.tab)
    }
    static func allows(_ t: Navigator.Tab) -> Bool {
        switch t {
        case .home, .search: return !hides("discover")
        case .live: return !isKid && !hides("liveTv")
        case .library: return !hides("library")
        case .more: return true
        }
    }
    static func allows(_ r: Route) -> Bool {
        switch r {
        case .addons: !isKid && !hides("addons")
        case .calendar: !isKid && !hides("calendar")
        // Their sources are not made for children.
        case .manga, .books, .music, .settings: !isKid
        case .themes: true
        }
    }
    static func hides(_ tab: String) -> Bool { profile?.hides(tab) == true }

    private nonisolated static let unsafe: Set<String> = ["action", "biography", "crime", "history", "horror", "romance", "thriller", "war"]
    static func shown(_ all: [Meta]) -> [Meta] {
        let kid = isKid, movies = !hides("movies"), shows = !hides("shows"), anime = !hides("anime")
        guard kid || !movies || !shows || !anime else { return all }
        return all.filter { m in
            let isAnime = m.type == "anime" || m.id.hasPrefix("kitsu:")
            return (!kid || forKids(m)) && (isAnime ? anime : m.type == "movie" ? movies : m.type == "series" ? shows : true)
        }
    }
    /// dropUnsafeCinemetaKids and dropUnreleased in src/views/kids/kids-filter.ts.
    nonisolated static func forKids(_ m: Meta, now: Date = Date()) -> Bool {
        let g = m.genres ?? []
        if g.contains(where: { unsafe.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }) { return false }
        guard g.contains("Family") || (g.contains("Animation") && g.contains("Comedy")) else { return false }
        if let d = m.released.flatMap(ISODate.parse) { return d <= now }
        return m.releaseInfo.flatMap { Int($0.prefix(4)) }.map { $0 <= Calendar.current.component(.year, from: now) } ?? true
    }
}

/// Decides when "Who's watching?" is shown, and how long a child may watch.
@MainActor @Observable
final class ProfileGate {
    static let shared = ProfileGate()
    enum Ask: String, CaseIterable {
        case launch, after15, after30, never
        var title: String { switch self { case .launch: "At every start"; case .after15: "After 15 minutes away"; case .after30: "After 30 minutes away"; case .never: "Never" } }
        var minutes: Double? { switch self { case .after15: 15; case .after30: 30; default: nil } }
    }
    var ask: Ask { didSet { UserDefaults.standard.set(ask.rawValue, forKey: "profile.ask") } }
    private(set) var isOpen = false
    /// Opened by the user, who can close it again.
    private(set) var canClose = false
    /// The child's time for today is over.
    private(set) var isTimeUp = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let d = UserDefaults.standard

    private init() {
        ask = Ask(rawValue: d.string(forKey: "profile.ask") ?? "") ?? .launch
        isOpen = isDue(atStart: true)
        #if DEBUG
        // The scripts that photograph and test the app cannot answer.
        if ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("HARBOR_") }) { isOpen = false }
        #endif
        checkTime()
    }
    private func isDue(atStart: Bool) -> Bool {
        let s = HarborSync.shared
        guard HarborAccount.shared.isSignedIn, let me = s.profile else { return false }
        if atStart, ProfileLock.isSet(.profile, me.id) { return true }
        guard s.profiles.count > 1 else { return false }
        guard let m = ask.minutes else { return ask == .launch && atStart }
        return Date().timeIntervalSince1970 - d.double(forKey: "profile.seen") > m * 60
    }
    func require() { canClose = false; isOpen = true; Navigator.shared.restart() }
    func open() { canClose = true; isOpen = true }
    func close() {
        isOpen = false
        canClose = false
        waiting.forEach { $0.resume() }
        waiting = []
        checkTime()
    }
    /// Nothing is fetched for a profile before the user has said who they are.
    func passed() async { if isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func left() { if !isOpen { d.set(Date().timeIntervalSince1970, forKey: "profile.seen") } }
    /// True if the app has to be covered again.
    func returned() -> Bool {
        checkTime()
        // Whoever is watching stays the one who is watching.
        guard !isOpen, !PlayerController.shared.isPlaying, isDue(atStart: false) else { return false }
        isOpen = true
        return true
    }

    // MARK: Time limit

    private var today: String { let c = Calendar.current.dateComponents([.year, .month, .day], from: Date()); return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)" }
    private func timeKey(_ id: String) -> String { "profile.time.\(id)" }
    private func used(_ id: String) -> (seconds: Double, isUnlocked: Bool) {
        guard let o = d.dictionary(forKey: timeKey(id)), o["day"] as? String == today else { return (0, false) }
        return (o["seconds"] as? Double ?? 0, o["unlocked"] as? Bool ?? false)
    }
    private func checkTime() {
        guard let p = HarborSync.shared.profile, let limit = p.kid?.curfewMinutes, limit > 0 else { isTimeUp = false; return }
        let u = used(p.id)
        isTimeUp = !u.isUnlocked && u.seconds >= Double(limit) * 60
    }
    /// Counts what a child watches; the limit is for each day.
    func watched(_ seconds: Double) {
        guard let p = HarborSync.shared.profile, p.kid?.curfewMinutes != nil else { return }
        let u = used(p.id)
        d.set(["day": today, "seconds": u.seconds + seconds, "unlocked": u.isUnlocked] as [String: Any], forKey: timeKey(p.id))
        checkTime()
        if isTimeUp { PlayerController.shared.close() }
    }
    func unlockToday() {
        guard let p = HarborSync.shared.profile else { return }
        d.set(["day": today, "seconds": used(p.id).seconds, "unlocked": true] as [String: Any], forKey: timeKey(p.id))
        checkTime()
    }
}

/// A profile as the editor changes it. Everything else the account has about it stays.
struct ProfileDraft: Equatable {
    static let colors = ["#7dd3fc", "#60a5fa", "#a78bfa", "#f472b6", "#fb7185", "#fb923c", "#fbbf24", "#a3e635", "#34d399", "#22d3ee"]
    static let tabs = [("discover", "Home and search"), ("movies", "Movies"), ("shows", "Shows"), ("anime", "Anime"), ("liveTv", "Live TV"), ("calendar", "Calendar"), ("library", "Library"), ("addons", "Add-ons")]
    var name = ""
    var avatar: String?
    var color: String
    var kid: HarborSync.Kid?
    var hidden: Set<String> = []

    init(color: String) { self.color = color }
    init(_ p: HarborSync.Profile) {
        (name, avatar, color, kid) = (p.name, p.avatar, p.color ?? Self.colors[0], p.kid)
        hidden = Set((p.lockedTabs ?? [:]).filter(\.value).keys)
    }
    static func nextColor(_ all: [HarborSync.Profile]) -> String { colors.first { c in !all.contains { $0.color == c } } ?? colors[all.count % colors.count] }

    private var fields: [String: Any] {
        ["name": name.trimmingCharacters(in: .whitespaces), "avatar": avatar as Any? ?? NSNull(), "color": color]
    }
    /// The account's rows with this profile in them.
    func written(to rows: [[String: Any]], id: String, isNew: Bool, was: ProfileDraft?, now: Double) -> [[String: Any]] {
        var rows = rows
        let i = rows.firstIndex { $0["syncId"] as? String == id }
        if i == nil, !isNew { return rows }
        var row: [String: Any] = i.map { rows[$0] } ?? ["syncId": id, "isPrimary": false, "kid": NSNull(), "hideContent": NSNull(), "lockedTabs": NSNull(), "settingsLinked": true, "createdAt": now, "deletedAt": NSNull()]
        row.merge(fields) { $1 }
        if was?.kid != kid || isNew {
            row["kid"] = kid.map { ["age": $0.age, "curfewMinutes": $0.curfewMinutes as Any? ?? NSNull()] as [String: Any] } as Any? ?? NSNull()
        }
        if was?.hidden != hidden, !(isNew && hidden.isEmpty) {
            // "sports" is a section only the desktop has.
            var tabs = row["lockedTabs"] as? [String: Any] ?? ["sports": false]
            for (k, _) in Self.tabs { tabs[k] = hidden.contains(k) }
            row["lockedTabs"] = tabs
        }
        row["updatedAt"] = now
        if let i { rows[i] = row } else { rows.append(row) }
        return rows
    }
    /// The row stays with a date, or a device that has not heard of it would bring the profile back.
    static func deleted(_ id: String, from rows: [[String: Any]], now: Double) -> [[String: Any]] {
        rows.map { r in
            guard r["syncId"] as? String == id, r["isPrimary"] as? Bool != true else { return r }
            return r.merging(["deletedAt": now, "updatedAt": now]) { $1 }
        }
    }
}
