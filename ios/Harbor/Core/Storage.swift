import Foundation
import Security

enum Keychain {
    private static func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.harbor.ios", kSecAttrAccount: key]
    }
    static func set(_ value: String?, _ key: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var q = query(key)
        q[kSecValueData] = Data(value.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

enum Files {
    static let support: URL = {
        let u = URL.applicationSupportDirectory.appending(path: "Harbor")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    /// Visible in the Files app, so media can be dropped in from a computer.
    static func documents(_ sub: String) -> URL {
        let u = URL.documentsDirectory.appending(path: sub)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: support.appending(path: name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    static func save<T: Encodable>(_ value: T, _ name: String) {
        guard let d = try? JSONEncoder().encode(value) else { return }
        try? d.write(to: support.appending(path: name),
                     options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Copies files the user picked into the app. Returns how many arrived.
    static func importPicked(_ urls: [URL], into folder: String) -> Int {
        let dir = documents(folder)
        var done = 0
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            let target = dir.appending(path: u.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) { done += 1; continue }
            if (try? FileManager.default.copyItem(at: u, to: target)) != nil { done += 1 }
        }
        return done
    }

    static func list(_ folder: String, extensions: Set<String>) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: documents(folder), includingPropertiesForKeys: nil)) ?? []
        return all.filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
