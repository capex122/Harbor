import Foundation

/// Keys for services that need the user's own account. They live in the keychain, and a Harbor account brings them along.
enum ServiceKey: String, CaseIterable, Identifiable {
    case tmdb = "tmdbKey", omdb = "omdbKey", mdblist = "mdblistKey"
    var id: String { rawValue }
    var title: String { switch self { case .tmdb: "TMDB"; case .omdb: "OMDb"; case .mdblist: "MDBList" } }
    var value: String {
        get { Keychain.get("key." + rawValue) ?? "" }
        nonmutating set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), "key." + rawValue) }
    }
}

/// Everything the desktop shows about a title besides its story. Each service is asked on its own, so one that does
/// not answer only leaves its part out. Answers are kept for days; opening a title again costs no network.
struct TitleFacts: Sendable {
    struct Person: Hashable, Identifiable, Sendable { var id: String; var name: String; var role: String?; var image: String? }
    struct Row: Hashable, Identifiable, Sendable { var label: String; var value: String; var id: String { label } }
    struct Score: Hashable, Identifiable, Sendable { var source: String; var value: String; var id: String { source } }
    struct Award: Hashable, Identifiable, Sendable { var name: String; var year: Int?; var won: Bool; var id: String { "\(name)|\(year ?? 0)|\(won)" } }
    struct Trailer: Hashable, Identifiable, Sendable { var id: String; var title: String }
    struct Guide: Hashable, Identifiable, Sendable { var category: String; var severity: String; var id: String { category } }

    var rating: Double?
    var votes: Int?
    var scores: [Score] = []
    var certification: String?
    var directors: [String] = []
    var writers: [String] = []
    var people: [Person] = []
    var rows: [Row] = []
    var awardsLine: String?
    var awards: [Award] = []
    var trailers: [Trailer] = []
    var guide: [Guide] = []
    /// Keyed "season:episode".
    var episodeRatings: [String: Double] = [:]

    fileprivate mutating func add(_ label: String, _ value: String?) {
        guard let value, !value.isEmpty, !rows.contains(where: { $0.label == label }) else { return }
        rows.append(Row(label: label, value: value))
    }
    /// For a source that knows it better.
    fileprivate mutating func set(_ label: String, _ value: String?) {
        guard let value, !value.isEmpty else { return }
        if let i = rows.firstIndex(where: { $0.label == label }) { rows[i].value = value } else { add(label, value) }
    }
}

enum TitleFactsLoader {
    private typealias JSON = [String: Any]
    private static let harbor = "https://harborcommunity.site/api"
    private static let oneDay: TimeInterval = 86_400

    private static func get(_ link: String, days: Double, accept: String? = nil) async -> Any? {
        guard let u = URL(string: link) else { return nil }
        var h = ["User-Agent": "Harbor"]
        if let accept { h["Accept"] = accept }
        guard let d = try? await HTTP.get(u, headers: h, maxAge: days * oneDay, timeout: 20) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
    private static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
    private static func strings(_ v: Any?) -> [String] { v as? [String] ?? (v as? String).map { $0.components(separatedBy: ", ") } ?? [] }
    private static func day(_ s: String?) -> String? {
        guard let s, let d = ISODate.parse(s) else { return nil }
        // The value is a calendar day, so the phone's time zone must not move it.
        var f = Date.FormatStyle(date: .abbreviated, time: .omitted)
        f.timeZone = .gmt
        return d.formatted(f)
    }
    private static func money(_ v: Any?) -> String? {
        guard let n = number(v), n > 0 else { return nil }
        return n.formatted(.currency(code: "USD").precision(.fractionLength(0)))
    }
    /// TVDB uses three-letter codes, for which iOS has no names.
    private static let regions = [
        "usa": "US", "gbr": "GB", "can": "CA", "aus": "AU", "nzl": "NZ", "irl": "IE", "fra": "FR", "deu": "DE", "aut": "AT", "che": "CH", "ita": "IT",
        "esp": "ES", "prt": "PT", "bra": "BR", "mex": "MX", "arg": "AR", "col": "CO", "chl": "CL", "nld": "NL", "bel": "BE", "dnk": "DK", "swe": "SE",
        "nor": "NO", "fin": "FI", "isl": "IS", "pol": "PL", "cze": "CZ", "svk": "SK", "hun": "HU", "rou": "RO", "grc": "GR", "tur": "TR", "rus": "RU",
        "ukr": "UA", "isr": "IL", "egy": "EG", "sau": "SA", "are": "AE", "kwt": "KW", "lbn": "LB", "jor": "JO", "syr": "SY", "irq": "IQ", "mar": "MA",
        "ind": "IN", "pak": "PK", "chn": "CN", "twn": "TW", "hkg": "HK", "jpn": "JP", "kor": "KR", "tha": "TH", "phl": "PH", "idn": "ID", "mys": "MY",
        "sgp": "SG", "vnm": "VN", "zaf": "ZA", "nga": "NG",
    ]
    private static func country(_ code: String) -> String {
        let two = regions[code.lowercased()] ?? code.uppercased()
        return Locale.current.localizedString(forRegionCode: two) ?? two
    }

    /// Calls `update` whenever a part is ready.
    @MainActor static func load(_ id: String, type: String, update: @escaping @MainActor (TitleFacts) -> Void) async {
        guard id.hasPrefix("tt"), id.dropFirst(2).allSatisfy(\.isNumber) else { return }
        let series = type != "movie"
        let tmdb = ServiceKey.tmdb.value, omdb = ServiceKey.omdb.value, mdblist = ServiceKey.mdblist.value
        var facts = TitleFacts()
        await withTaskGroup(of: (@Sendable (inout TitleFacts) -> Void)?.self) { g in
            g.addTask { await cinemeta(id, series) }
            g.addTask { await imdb(id) }
            g.addTask { await parental(id) }
            g.addTask { await awards(id) }
            if series {
                g.addTask { await episodes(id) }
                g.addTask { await tvdb(id) }
            }
            if !tmdb.isEmpty { g.addTask { await Self.tmdb(id, tmdb, series) } }
            if !omdb.isEmpty { g.addTask { await Self.omdb(id, omdb) } }
            if !mdblist.isEmpty { g.addTask { await Self.mdblist(id, mdblist, series) } }
            for await part in g {
                guard let part, !Task.isCancelled else { continue }
                part(&facts)
                update(facts)
            }
        }
    }
    private typealias Part = (@Sendable (inout TitleFacts) -> Void)?

    private static func cinemeta(_ id: String, _ series: Bool) async -> Part {
        guard let m = (await get("https://v3-cinemeta.strem.io/meta/\(series ? "series" : "movie")/\(id).json", days: 1) as? JSON)?["meta"] as? JSON else { return nil }
        let directors = strings(m["director"]), writers = strings(m["writer"]), cast = strings(m["cast"])
        let awards = (m["awards"] as? String).flatMap { $0 == "N/A" || $0.isEmpty ? nil : $0 }
        let country = m["country"] as? String, status = m["status"] as? String, released = day(m["released"] as? String)
        let runtime = m["runtime"] as? String, genres = strings(m["genres"] ?? m["genre"]).joined(separator: ", ")
        var seen = Set<String>()
        let trailers = (m["trailerStreams"] as? [JSON] ?? []).compactMap { t -> TitleFacts.Trailer? in
            guard let y = t["ytId"] as? String, y.range(of: "^[\\w-]{6,20}$", options: .regularExpression) != nil, seen.insert(y).inserted else { return nil }
            return .init(id: y, title: "Trailer \(seen.count)")
        }
        let videos = m["videos"] as? [JSON] ?? []
        let seasons = Set(videos.compactMap { number($0["season"]) }.filter { $0 > 0 }).count
        let count = videos.filter { (number($0["season"]) ?? 0) > 0 }.count
        return { f in
            f.directors = directors
            f.writers = writers
            f.awardsLine = awards
            f.trailers = trailers
            if f.people.isEmpty { f.people = cast.map { .init(id: $0, name: $0) } }
            f.add("Status", status)
            if series, count > 0 { f.add("Episodes", "\(count) in \(seasons) \(seasons == 1 ? "season" : "seasons")") }
            f.add(series ? "First aired" : "Released", released)
            f.add("Length", runtime)
            f.add("Country", country)
            f.add("Genres", genres)
        }
    }
    private static func imdb(_ id: String) async -> Part {
        guard let o = await get("\(harbor)/imdb/title/\(id)", days: 1) as? JSON, let r = number(o["rating"]), r > 0 else { return nil }
        let votes = number(o["votes"]).map(Int.init)
        return { $0.rating = r; $0.votes = votes }
    }
    private static func episodes(_ id: String) async -> Part {
        guard let o = (await get("\(harbor)/imdb/episodes/\(id)", days: 2) as? JSON)?["ratings"] as? JSON else { return nil }
        let all = o.compactMapValues(number)
        return { $0.episodeRatings = all }
    }
    private static func parental(_ id: String) async -> Part {
        guard let o = await get("\(harbor)/imdb/parental/\(id)", days: 14) as? JSON else { return nil }
        let guide = (o["categories"] as? [JSON] ?? []).compactMap { c -> TitleFacts.Guide? in
            guard let n = c["category"] as? String, let s = c["severity"] as? String else { return nil }
            return .init(category: n.replacingOccurrences(of: "_", with: " ").capitalized, severity: s.capitalized)
        }
        let rating = o["mpaRating"] as? String
        return { $0.guide = guide; $0.certification = $0.certification ?? rating }
    }

    private static func tvdb(_ id: String) async -> Part {
        guard let found = (await get("\(harbor)/tvdb/v4/search/remoteid/\(id)", days: 30) as? JSON)?["data"] as? [JSON],
              let n = found.compactMap({ number(($0["series"] as? JSON)?["id"]) }).first,
              let d = (await get("\(harbor)/tvdb/v4/series/\(Int(n))/extended", days: 2) as? JSON)?["data"] as? JSON else { return nil }
        func art(_ s: Any?) -> String? {
            guard let s = s as? String, !s.isEmpty else { return nil }
            return s.hasPrefix("http") ? s : "https://artworks.thetvdb.com\(s.hasPrefix("/") ? "" : "/")\(s)"
        }
        let people = (d["characters"] as? [JSON] ?? []).filter { $0["peopleType"] as? String == "Actor" }
            .sorted { (number($0["sort"]) ?? 99) < (number($1["sort"]) ?? 99) }.prefix(24).enumerated().compactMap { i, c -> TitleFacts.Person? in
                guard let name = c["personName"] as? String else { return nil }
                return .init(id: "\(i)-\(name)", name: name, role: c["name"] as? String, image: art(c["personImgURL"]) ?? art(c["image"]))
            }
        let status = (d["status"] as? JSON)?["name"] as? String
        let network = ((d["latestNetwork"] as? JSON) ?? (d["originalNetwork"] as? JSON))?["name"] as? String
        let ratings = d["contentRatings"] as? [JSON] ?? []
        func rated(_ region: String) -> String? {
            ratings.first { regions[($0["country"] as? String ?? "").lowercased()] == region }?["name"] as? String
        }
        let certification = rated(Locale.current.region?.identifier ?? "US") ?? rated("US")
        let first = day(d["firstAired"] as? String), last = day(d["lastAired"] as? String), next = day(d["nextAired"] as? String)
        let origin = (d["originalCountry"] as? String).map(country)
        let language = (d["originalLanguage"] as? String).map { Lang.name($0) }
        let length = number(d["averageRuntime"]).flatMap { $0 > 0 ? "\(Int($0)) min" : nil }
        let studios = (d["companies"] as? [JSON] ?? []).filter { c in
            let kind = (c["companyType"] as? JSON)?["companyTypeName"] as? String ?? ""
            return kind.contains("Studio") || kind.contains("Production")
        }.compactMap { $0["name"] as? String }.prefix(4).joined(separator: ", ")
        return { f in
            if !people.isEmpty { f.people = people }
            f.certification = certification ?? f.certification
            f.set("Status", status)
            f.set("First aired", first)
            f.add("Last aired", last)
            f.add("Next episode", next)
            f.add("Network", network)
            f.add("Studio", studios)
            f.set("Length", length)
            f.set("Country", origin)
            f.add("Original language", language)
        }
    }

    /// Wikidata knows each award by name; the ids come from IMDb.
    private static func awards(_ id: String) async -> Part {
        let q = """
        SELECT ?won ?awardLabel ?year WHERE { ?f wdt:P345 "\(id)". { ?f p:P166 ?s. ?s ps:P166 ?award. BIND(1 AS ?won) } UNION { ?f p:P1411 ?s. ?s ps:P1411 ?award. BIND(0 AS ?won) } OPTIONAL { ?s pq:P585 ?t. BIND(YEAR(?t) AS ?year) } SERVICE wikibase:label { bd:serviceParam wikibase:language "en". } }
        """
        guard let o = await get("https://query.wikidata.org/sparql?format=json&query=\(HTTP.encode(q))", days: 30, accept: "application/sparql-results+json") as? JSON,
              let rows = (o["results"] as? JSON)?["bindings"] as? [JSON] else { return nil }
        func value(_ r: JSON, _ k: String) -> String? { (r[k] as? JSON)?["value"] as? String }
        return awardsPart(rows.compactMap { r in
            guard let name = value(r, "awardLabel"), name.range(of: "^Q\\d+$", options: .regularExpression) == nil else { return nil }
            return .init(name: name, year: value(r, "year").flatMap { Int($0) }, won: value(r, "won") == "1")
        })
    }
    static func sorted(_ all: [TitleFacts.Award]) -> [TitleFacts.Award] {
        let won = Set(all.filter(\.won).map(\.name))
        let famous = ["Academy Award", "Emmy", "Golden Globe", "BAFTA", "British Academy", "Screen Actors Guild", "Palme", "Golden Lion", "Golden Bear"]
        func rank(_ a: TitleFacts.Award) -> Int { famous.firstIndex { a.name.contains($0) } ?? famous.count }
        // A win is listed once, not also as the nomination it began with.
        return Array(Set(all.filter { $0.won || !won.contains($0.name) }))
            .sorted { ($0.won ? 0 : 1, rank($0), $0.name, $0.year ?? 0) < ($1.won ? 0 : 1, rank($1), $1.name, $1.year ?? 0) }
    }
    private static func awardsPart(_ all: [TitleFacts.Award]) -> Part {
        let list = sorted(all)
        return { $0.awards = list }
    }

    private static func tmdb(_ id: String, _ key: String, _ series: Bool) async -> Part {
        // Newer credentials are long tokens; both kinds are accepted as in the desktop app.
        let isToken = key.count > 40
        func ask(_ path: String, _ days: Double) async -> JSON? {
            guard let u = URL(string: "https://api.themoviedb.org/3/\(path)\(isToken ? "" : "&api_key=\(HTTP.encode(key))")") else { return nil }
            guard let d = try? await HTTP.get(u, headers: isToken ? ["Authorization": "Bearer \(key)"] : [:], maxAge: days * oneDay) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? JSON
        }
        let kind = series ? "tv" : "movie"
        guard let hit = (await ask("find/\(id)?external_source=imdb_id", 30)?["\(kind)_results"] as? [JSON])?.first, let n = number(hit["id"]),
              let d = await ask("\(kind)/\(Int(n))?append_to_response=credits,release_dates,watch%2Fproviders", 2) else { return nil }
        let people = ((d["credits"] as? JSON)?["cast"] as? [JSON] ?? []).prefix(24).enumerated().compactMap { i, c -> TitleFacts.Person? in
            guard let name = c["name"] as? String else { return nil }
            return .init(id: "\(i)-\(name)", name: name, role: c["character"] as? String, image: (c["profile_path"] as? String).map { "https://image.tmdb.org/t/p/w185\($0)" })
        }
        let score = number(d["vote_average"]).flatMap { $0 > 0 ? $0.formatted(.number.precision(.fractionLength(1))) : nil }
        let budget = money(d["budget"]), revenue = money(d["revenue"])
        let studio = (d["production_companies"] as? [JSON] ?? []).compactMap { $0["name"] as? String }.prefix(4).joined(separator: ", ")
        let language = (d["original_language"] as? String).map { Lang.name($0) }
        let title = (d["original_title"] ?? d["original_name"]) as? String, shown = (d["title"] ?? d["name"]) as? String
        let region = Locale.current.region?.identifier ?? "US"
        let releases = (d["release_dates"] as? JSON)?["results"] as? [JSON] ?? []
        let local = releases.first { $0["iso_3166_1"] as? String == region } ?? releases.first { $0["iso_3166_1"] as? String == "US" }
        let certification = (local?["release_dates"] as? [JSON] ?? []).compactMap { $0["certification"] as? String }.first { !$0.isEmpty }
        let watch = (((d["watch/providers"] as? JSON)?["results"] as? JSON)?[region] as? JSON)?["flatrate"] as? [JSON] ?? []
        let services = watch.compactMap { $0["provider_name"] as? String }.joined(separator: ", ")
        return { f in
            if !people.isEmpty, f.people.allSatisfy({ $0.image == nil }) { f.people = people }
            if let score { f.scores.append(.init(source: "TMDB", value: score)) }
            f.certification = f.certification ?? certification
            f.add("Studio", studio)
            f.add("Original language", language)
            if title != shown { f.add("Original title", title) }
            f.add("Budget", budget)
            f.add("Revenue", revenue)
            f.add("Streams on", services)
        }
    }
    private static func omdb(_ id: String, _ key: String) async -> Part {
        guard let o = await get("https://www.omdbapi.com/?i=\(id)&apikey=\(HTTP.encode(key))", days: 2) as? JSON, o["Response"] as? String == "True" else { return nil }
        let scores = (o["Ratings"] as? [JSON] ?? []).compactMap { r -> TitleFacts.Score? in
            guard let s = r["Source"] as? String, let v = r["Value"] as? String, s != "Internet Movie Database" else { return nil }
            return .init(source: s, value: v)
        }
        let box = (o["BoxOffice"] as? String).flatMap { $0 == "N/A" ? nil : $0 }
        let rated = (o["Rated"] as? String).flatMap { ["N/A", "Not Rated"].contains($0) ? nil : $0 }
        return { f in
            for s in scores where !f.scores.contains(where: { $0.source == s.source }) { f.scores.append(s) }
            f.add("Box office (US)", box)
            f.certification = f.certification ?? rated
        }
    }
    private static func mdblist(_ id: String, _ key: String, _ series: Bool) async -> Part {
        guard let o = await get("https://api.mdblist.com/imdb/\(series ? "show" : "movie")/\(id)?apikey=\(HTTP.encode(key))", days: 2) as? JSON else { return nil }
        let names = ["tomatoes": ("Rotten Tomatoes", "%"), "popcorn": ("RT audience", "%"), "audience": ("RT audience", "%"), "tomatoesaudience": ("RT audience", "%"),
                     "metacritic": ("Metacritic", "/100"), "letterboxd": ("Letterboxd", "/5"), "trakt": ("Trakt", "%")]
        var scores = (o["ratings"] as? [JSON] ?? []).compactMap { r -> TitleFacts.Score? in
            guard let s = r["source"] as? String, let n = names[s], let v = number(r["value"]), v > 0 else { return nil }
            return .init(source: n.0, value: v.formatted(.number.precision(.fractionLength(0...1))) + n.1)
        }
        if let s = number(o["score"]), s > 0 { scores.append(.init(source: "MDBList", value: "\(Int(s))/100")) }
        let all = scores
        return { f in for s in all where !f.scores.contains(where: { $0.source == s.source }) { f.scores.append(s) } }
    }
}
