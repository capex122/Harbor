import CryptoKit
import Foundation

struct HTTPError: LocalizedError {
    var status: Int
    var errorDescription: String? { "The server answered with an error (\(status))." }
}

/// One session for all API traffic. The radio is one of the biggest battery costs in a browsing app, so
/// answers are kept on disk with a lifetime, identical requests in flight are shared, and a stale answer is
/// used when the network fails.
enum HTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 4
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    static func get(_ url: URL, headers: [String: String] = [:], maxAge: TimeInterval = 0,
                    timeout: TimeInterval = 20) async throws -> Data {
        guard maxAge > 0 else { return try await fetch(url, headers: headers, timeout: timeout) }
        return try await ResponseCache.shared.data(for: url, headers: headers, maxAge: maxAge, timeout: timeout)
    }

    static func json<T: Decodable>(_ type: T.Type, _ url: URL, headers: [String: String] = [:],
                                   maxAge: TimeInterval = 0, timeout: TimeInterval = 20) async throws -> T {
        let data = try await get(url, headers: headers, maxAge: maxAge, timeout: timeout)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func postJSON(_ url: URL, body: Any, headers: [String: String] = [:]) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(r)
    }

    fileprivate static func fetch(_ url: URL, headers: [String: String], timeout: TimeInterval) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        return try await send(r)
    }

    private static func send(_ r: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw HTTPError(status: status) }
        return data
    }

    /// Some addons choose their catalog by region (see addonAcceptLanguage in src/lib/addons.ts).
    private static let acceptLanguage: String = {
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let region = Locale.current.region?.identifier ?? "US"
        return lang == "en" ? "en-\(region),en;q=0.8" : "\(lang)-\(region),\(lang);q=0.9,en;q=0.8"
    }()

    /// encodeURIComponent.
    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
    private static let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
}

actor ResponseCache {
    static let shared = ResponseCache()
    private let dir: URL
    private var inflight: [String: Task<Data, Error>] = [:]

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "responses")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func data(for url: URL, headers: [String: String], maxAge: TimeInterval, timeout: TimeInterval) async throws -> Data {
        let auth = headers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let key = SHA256.hash(data: Data("\(url.absoluteString)|\(auth)".utf8)).map { String(format: "%02x", $0) }.joined()
        let file = dir.appending(path: key)
        if let age = Self.age(file), age < maxAge, let hit = try? Data(contentsOf: file) { return hit }
        if let running = inflight[key] { return try await running.value }
        let task = Task { try await HTTP.fetch(url, headers: headers, timeout: timeout) }
        inflight[key] = task
        defer { inflight[key] = nil }
        do {
            let fresh = try await task.value
            try? fresh.write(to: file, options: .atomic)
            return fresh
        } catch {
            if let stale = try? Data(contentsOf: file) { return stale }
            throw error
        }
    }

    private static func age(_ file: URL) -> TimeInterval? {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate.map { Date().timeIntervalSince($0) }
    }

    func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Drops answers nobody asked for in two weeks.
    func trim() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where (Self.age(f) ?? 0) > 14 * 86_400 { try? FileManager.default.removeItem(at: f) }
    }
}
