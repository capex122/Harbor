import CryptoKit
import Observation
import UIKit
import WebKit

/// Runs manga and eBook sources with the desktop app's own code (engine/build.mjs). The page it runs in is never
/// shown and has no network: a source can only ask for addresses, and SourceHTTP decides about them. The page is
/// closed again when nothing has used it for a while, so it costs no battery in the background.
@MainActor
final class SourceEngine: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    static let shared = SourceEngine()
    /// How the engine gets the program text of an installed source.
    var code: (String) -> String? = { SourceStore.shared.code($0) }
    private var web: WKWebView?
    private var ready: Task<WKWebView, Error>?
    private var loading: CheckedContinuation<Void, Error>?
    private var running = 0
    private var closing: Task<Void, Never>?

    struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }

    /// `args` is the JSON text of the argument list.
    func call(_ name: String, _ args: String) async throws -> Data {
        running += 1
        closing?.cancel()
        defer { running -= 1; closeLater() }
        let w = try await page()
        let script = """
        try { return "1" + await window.harborCall(name, args) } catch (e) { return "0" + ((e && e.message) || e) }
        """
        let answer = try await w.callAsyncJavaScript(script, arguments: ["name": name, "args": args], in: nil, contentWorld: .page) as? String ?? "0"
        try Task.checkCancellation()
        guard answer.first == "1" else { throw Failure(message: Self.readable(String(answer.dropFirst()))) }
        return Data(answer.dropFirst().utf8)
    }

    func call<T: Decodable>(_ type: T.Type, _ name: String, _ args: any Encodable...) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await call(name, "[" + args.map(Self.json).joined(separator: ",") + "]"))
    }

    nonisolated static func json(_ v: any Encodable) -> String {
        let e = JSONEncoder()
        // Like JSON.stringify, because some ids are JSON text themselves.
        e.outputFormatting = .withoutEscapingSlashes
        return (try? e.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    /// Source errors can carry a whole stack; the first line says what went wrong.
    private static func readable(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let clean = line.replacingOccurrences(of: "Error: ", with: "")
        return clean.isEmpty ? "The source did not answer." : String(clean.prefix(240))
    }

    private func page() async throws -> WKWebView {
        if let web, ready != nil { return web }
        if let ready { return try await ready.value }
        let t = Task { try await open() }
        ready = t
        do { return try await t.value } catch { ready = nil; throw error }
    }

    private func open() async throws -> WKWebView {
        guard let html = Bundle.main.url(forResource: "engine", withExtension: "html"),
              let js = Bundle.main.url(forResource: "engine", withExtension: "js") else { throw Failure(message: "The source engine is missing.") }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.preferences.inactiveSchedulingPolicy = .none
        c.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "harbor")
        c.userContentController.addUserScript(WKUserScript(source: try String(contentsOf: js, encoding: .utf8),
                                                           injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .page))
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: c)
        w.navigationDelegate = self
        w.isUserInteractionEnabled = false
        w.accessibilityElementsHidden = true
        w.alpha = 0.01
        // iOS suspends the scripts of a page that is in no window.
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first?.insertSubview(w, at: 0)
        web = w
        let text = try String(contentsOf: html, encoding: .utf8)
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            loading = k
            w.loadHTMLString(text, baseURL: URL(string: "https://harbor.invalid/"))
        }
        return w
    }

    private func closeLater() {
        guard running == 0 else { return }
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    func close() {
        guard running == 0 else { return }
        discard()
    }

    private func discard() {
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web?.removeFromSuperview()
        web = nil
        ready = nil
        loading?.resume(throwing: Failure(message: "The source engine stopped."))
        loading = nil
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loading?.resume(); loading = nil }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loading?.resume(throwing: e); loading = nil }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { discard() }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(a.request.url?.host() == "harbor.invalid" || a.request.url?.scheme == "about" ? .allow : .cancel)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, let m = message.body as? [String: Any] else { return (nil, "bad request") }
        if m["kind"] as? String == "code" {
            guard let key = m["key"] as? String, let source = code(key) else { return (["error": "This source is not installed."], nil) }
            return (["source": source], nil)
        }
        do { return (try await SourceHTTP.send(m), nil) } catch { return (["error": error.localizedDescription], nil) }
    }
}

/// Requests of sources. They carry no cookies of the user, except for a site whose check the user passed.
enum SourceHTTP {
    static let limit = 8 << 20
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 45
        c.timeoutIntervalForResource = 120
        return URLSession(configuration: c)
    }()
    /// Lets the tests answer without a network.
    nonisolated(unsafe) static var stub: ((URL) -> (Int, Data)?)?

    /// The page checks the first address; a redirect is only seen here.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        let follow: Bool
        init(_ f: Bool) { follow = f }
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? {
            guard follow, let u = newRequest.url, SourceHTTP.isPublic(u) else { return nil }
            return newRequest
        }
    }

    static func isPublic(_ u: URL) -> Bool {
        guard ["http", "https"].contains(u.scheme?.lowercased() ?? ""), var h = u.host()?.lowercased() else { return false }
        h = h.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || [".localhost", ".local", ".internal"].contains(where: h.hasSuffix) { return false }
        if h.contains(":") {
            return !(h == "::1" || h == "::" || h.hasPrefix("::ffff:") || h.hasPrefix("fe80:") || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("64:ff9b:"))
        }
        let p = h.split(separator: ".").compactMap { UInt8($0) }
        guard p.count == 4, h.split(separator: ".").count == 4 else { return true }
        switch (p[0], p[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168), (100, 64...127): return false
        default: return true
        }
    }

    static func send(_ m: [String: Any]) async throws -> [String: Any] {
        guard let s = m["url"] as? String, let url = URL(string: s), isPublic(url) else { throw SourceEngine.Failure(message: "This address is not allowed.") }
        if let stub {
            let (status, data) = stub(url) ?? (404, Data())
            return ["status": status, "headers": ["content-type": "text/html"], "body": data.base64EncodedString(), "url": s]
        }
        var r = URLRequest(url: url)
        r.httpMethod = m["method"] as? String ?? "GET"
        for (k, v) in m["headers"] as? [String: String] ?? [:] { r.setValue(v, forHTTPHeaderField: k) }
        if let b = m["body"] as? String { r.httpBody = Data(base64Encoded: b) }
        let passed = await SiteCheck.shared.headers(url)
        passed.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        // To a file, so an endless answer cannot fill the memory.
        let (file, response) = try await session.download(for: r, delegate: Redirects(m["follow"] as? Bool ?? true))
        defer { try? FileManager.default.removeItem(at: file) }
        guard let h = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= limit else { throw SourceEngine.Failure(message: "The answer of the site is too large.") }
        let data = try Data(contentsOf: file)
        if h.value(forHTTPHeaderField: "cf-mitigated") == "challenge" {
            await SiteCheck.shared.ask(h.url ?? url)
            throw SourceEngine.Failure(message: "\(url.host() ?? "The site") wants to check that you are a person.")
        }
        var headers: [String: String] = [:]
        for (k, v) in h.allHeaderFields { headers["\(k)".lowercased()] = "\(v)" }
        // URLSession has already unpacked the body.
        headers["content-encoding"] = nil
        headers["content-length"] = nil
        return ["status": h.statusCode, "headers": headers, "body": data.base64EncodedString(), "url": (h.url ?? url).absoluteString]
    }
}

/// Some sites show a "Are you a person" page first. The user answers it in a browser sheet; the site's own pass for
/// that browser is then used for this site only, until the app is closed.
@MainActor @Observable
final class SiteCheck {
    static let shared = SiteCheck()
    private(set) var waiting: URL?
    @ObservationIgnored private var passes: [String: [String: String]] = [:]

    func ask(_ u: URL) { waiting = u }
    func headers(_ u: URL) -> [String: String] {
        guard let h = u.host()?.lowercased() else { return [:] }
        return passes.first { h == $0.key || h.hasSuffix("." + $0.key) }?.value ?? [:]
    }
    func finish(_ u: URL, _ w: WKWebView) async {
        guard let host = u.host()?.lowercased() else { return }
        let all = await w.configuration.websiteDataStore.httpCookieStore.allCookies()
        let mine = all.filter { c in let d = c.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(); return host == d || host.hasSuffix("." + d) }
        guard let agent = try? await w.evaluateJavaScript("navigator.userAgent") as? String else { return }
        passes[host] = ["Cookie": mine.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), "User-Agent": agent]
        waiting = nil
    }
}

/// An installed source. `id` and `kind` are the same as on the desktop, so accounts can sync them.
struct SourceRecord: Codable, Hashable, Sendable {
    enum Media: String, Codable, Sendable { case manga, ebook }
    enum Kind: String, Codable, Sendable { case plugin, mangayomi, html }
    var media: Media
    var kind: Kind
    var id: String
    var name: String
    var version: String?
    var lang: String?
    var nsfw: Bool?
    var icon: String?
    var repo: String?
    var baseUrl: String?
    var apiUrl: String?
    var config: String?
    var hasTags: Bool?
    var hash: String?
    var enabled: Bool?
    var isOn: Bool { enabled != false }
    var key: String { "\(media.rawValue):\(id)" }
    /// Book ids carry the kind of the provider in front.
    var bookProvider: String { kind == .plugin ? "plugin:\(id)" : id }
    /// Pictures of many sites load only for visitors of the site.
    var headers: [String: String] {
        guard let baseUrl, let u = URL(string: baseUrl), let s = u.scheme, let h = u.host() else { return [:] }
        return ["Referer": "\(s)://\(h)/"]
    }
}

/// Something a repository offers. `raw` is what the engine needs to install it.
struct SourceOffer: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var version: String
    var lang: String
    var nsfw: Bool
    var icon: String?
    var raw: String
}

struct SourceListing: Sendable {
    var name: String
    var url: String
    var offers: [SourceOffer]
    var site: SourceRecord?
}

@MainActor @Observable
final class SourceStore {
    static let shared = SourceStore()
    private(set) var records: [SourceRecord] = []
    /// Address of every repository, with what it holds.
    private(set) var repos: [String: SourceRecord.Media] = [:]
    @ObservationIgnored private let file: String
    private struct Saved: Codable { var records: [SourceRecord]; var repos: [String: SourceRecord.Media] }

    init(file: String = "sources.json") {
        self.file = file
        if let s = Files.load(Saved.self, file) { records = s.records; repos = s.repos }
    }

    func on(_ m: SourceRecord.Media) -> [SourceRecord] { records.filter { $0.media == m && $0.isOn } }
    func record(_ m: SourceRecord.Media, _ id: String) -> SourceRecord? { records.first { $0.media == m && $0.id == id } }

    private static func codeFile(_ key: String) -> URL {
        let dir = Files.support.appending(path: "sources")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: hash(key) + ".js")
    }
    static func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
    func code(_ key: String) -> String? { try? String(contentsOf: Self.codeFile(key), encoding: .utf8) }

    func browse(_ media: SourceRecord.Media, _ input: String) async throws -> SourceListing {
        let data = try await SourceEngine.shared.call("browse", "[\(SourceEngine.json(media)),\(SourceEngine.json(input))]")
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        let offers = (o["entries"] as? [[String: Any]] ?? []).compactMap { e -> SourceOffer? in
            guard let id = e["id"] as? String, let name = e["name"] as? String,
                  let raw = try? JSONSerialization.data(withJSONObject: e), let text = String(data: raw, encoding: .utf8) else { return nil }
            return SourceOffer(id: id, name: name, version: e["version"] as? String ?? "", lang: e["lang"] as? String ?? "",
                               nsfw: e["nsfw"] as? Bool ?? false, icon: e["icon"] as? String, raw: text)
        }
        let site = (o["site"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { try? JSONDecoder().decode(SourceRecord.self, from: $0) }
        return SourceListing(name: o["name"] as? String ?? "", url: o["url"] as? String ?? "", offers: offers, site: site)
    }

    /// `expected` is the fingerprint another device saw; a file that has changed since is not installed unseen.
    func install(_ media: SourceRecord.Media, _ offer: SourceOffer, repo: String, expected: String? = nil, share: Bool = true) async throws {
        struct Answer: Decodable { var record: SourceRecord; var source: String }
        let data = try await SourceEngine.shared.call("install", "[\(SourceEngine.json(media)),\(offer.raw),\(SourceEngine.json(repo))]")
        let a = try JSONDecoder().decode(Answer.self, from: data)
        var r = a.record
        r.hash = Self.hash(a.source)
        if let expected, expected != r.hash { throw SourceEngine.Failure(message: "\(r.name) has changed since it was installed on your other device. Add it again here.") }
        try Data(a.source.utf8).write(to: Self.codeFile(r.key), options: .atomic)
        repos[repo] = media
        add(r, share: share)
    }

    /// `share` is off for what the account itself brought.
    func add(_ r: SourceRecord, share: Bool = true) {
        var r = r
        if let i = records.firstIndex(where: { $0.key == r.key }) { r.enabled = r.enabled ?? records[i].enabled; records[i] = r } else { records.append(r) }
        save()
        if share { HarborSync.shared.source(r) }
    }
    func setOn(_ r: SourceRecord, _ on: Bool, share: Bool = true) {
        guard let i = records.firstIndex(where: { $0.key == r.key }) else { return }
        records[i].enabled = on
        save()
        if share { HarborSync.shared.source(records[i]) }
    }
    func remove(_ r: SourceRecord, share: Bool = true) {
        records.removeAll { $0.key == r.key }
        try? FileManager.default.removeItem(at: Self.codeFile(r.key))
        if let repo = r.repo, !records.contains(where: { $0.repo == repo }) { repos[repo] = nil }
        save()
        if share { HarborSync.shared.source(r, removed: true) }
        Task { _ = try? await SourceEngine.shared.call("drop", "[\(SourceEngine.json(r.key))]") }
    }
    private func save() { Files.save(Saved(records: records, repos: repos), file) }
}
