import Foundation
import Observation
import UIKit

/// The account of Harbor itself. It carries the profiles of the desktop app with everything they share.
@MainActor @Observable
final class HarborAccount {
    static let shared = HarborAccount()
    private(set) var username: String?
    var isSignedIn: Bool { username != nil }

    nonisolated static let api = "https://harborcommunity.site/themes/api"
    @ObservationIgnored private var token: String?
    /// Also held here, so a keychain that refuses to store it costs a new sign-in at the next start, not the session.
    @ObservationIgnored private var refresh: String?
    @ObservationIgnored private var refreshing: Task<Void, Error>?

    struct Refused: LocalizedError {
        var status: Int
        var code: String
        var message: String
        var body: [String: Any] = [:]
        var errorDescription: String? { message }
    }

    init() {
        token = Keychain.get("harbor.token")
        refresh = Keychain.get("harbor.refresh")
        username = refresh == nil ? nil : (UserDefaults.standard.string(forKey: "harbor.username") ?? "Signed in")
    }

    /// Lets the tests answer without the real service.
    nonisolated(unsafe) static var stub: ((_ method: String, _ path: String, _ body: [String: Any]?, _ token: String?) -> (Int, Any))?

    private static func request(_ method: String, _ path: String, _ body: [String: Any]?, token: String?) async throws -> [String: Any] {
        let status: Int, answer: Any?
        if let stub { (status, answer) = stub(method, path, body, token) } else {
            guard let u = URL(string: api + path) else { throw URLError(.badURL) }
            var r = URLRequest(url: u, timeoutInterval: 30)
            r.httpMethod = method
            if let body {
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let (d, response) = try await HTTP.session.data(for: r)
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            answer = try? JSONSerialization.jsonObject(with: d)
        }
        let o = answer as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let code = o["error"] as? String ?? o["code"] as? String ?? ""
            throw Refused(status: status, code: code, message: Self.explain(status, code, o["message"] as? String, signingIn: token == nil), body: o)
        }
        return o
    }
    private static func explain(_ status: Int, _ code: String, _ message: String?, signingIn: Bool) -> String {
        if let message, !message.isEmpty { return message }
        switch status {
        case 401, 403 where signingIn: return "The user name or the password is wrong."
        case 429: return "Too many tries. Wait a minute and try again."
        case 500...: return "Harbor's server has a problem at the moment. Try again later."
        default: return "Harbor's server refused this (\(code.isEmpty ? "\(status)" : code))."
        }
    }

    func signIn(username name: String, password: String) async throws {
        let o = try await Self.request("POST", "/identity/api/login", ["username": name, "password": password], token: nil)
        guard let t = o["token"] as? String, let r = o["refresh"] as? String else { throw Refused(status: 0, code: "", message: "Harbor's server did not return a session.") }
        keep(t, r)
        username = (o["user"] as? [String: Any])?["username"] as? String ?? name
        UserDefaults.standard.set(username, forKey: "harbor.username")
    }
    private func keep(_ t: String, _ r: String) {
        token = t
        refresh = r
        Keychain.set(t, "harbor.token")
        Keychain.set(r, "harbor.refresh")
    }
    func signOut() {
        if let token { Task { _ = try? await Self.request("POST", "/auth/logout", [:], token: token) } }
        forget()
        HarborSync.shared.reset()
    }
    private func forget() {
        token = nil
        refresh = nil
        username = nil
        Keychain.set(nil, "harbor.token")
        Keychain.set(nil, "harbor.refresh")
        UserDefaults.standard.removeObject(forKey: "harbor.username")
    }

    /// A request for the signed-in user. An expired token is renewed once.
    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        guard isSignedIn else { throw Refused(status: 401, code: "signed_out", message: "You are not signed in to Harbor.") }
        if token == nil { try await renew() }
        do { return try await Self.request(method, path, body, token: token) } catch let e as Refused where e.status == 401 {
            try await renew()
            return try await Self.request(method, path, body, token: token)
        }
    }
    /// Refresh tokens work once, so two requests must never renew at the same time.
    private func renew() async throws {
        if let refreshing { return try await refreshing.value }
        let t = Task {
            guard let r = refresh else { throw Refused(status: 401, code: "signed_out", message: "Sign in to Harbor again.") }
            do {
                let o = try await Self.request("POST", "/identity/api/token/refresh", ["refresh": r], token: nil)
                guard let a = o["token"] as? String, let b = o["refresh"] as? String else { throw URLError(.cannotParseResponse) }
                keep(a, b)
            } catch let e as Refused where e.status == 401 && e.code == "refresh_invalid" {
                // Only the server's clear no ends the session; a bad network never does.
                forget()
                throw Refused(status: 401, code: e.code, message: "Your Harbor session has ended. Sign in again.")
            }
        }
        refreshing = t
        defer { refreshing = nil }
        try await t.value
    }
}
