import Foundation
import Observation
import SwiftUI

/// Installed addons. Starts with metadata and subtitles only (Cinemeta, Kitsu, OpenSubtitles). Like the desktop
/// app, Harbor bundles no content sources: the user adds their own or signs in to bring theirs along.
@MainActor @Observable
final class AddonStore {
    static let shared = AddonStore()
    private(set) var addons: [Addon] = []
    private(set) var isLoading = false
    var enabled: [Addon] { addons.filter(\.enabled) }

    init() { addons = Files.load([Addon].self, "addons.json") ?? [] }

    func start() async {
        guard addons.isEmpty, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        async let a = Self.load(AddonClient.cinemeta)
        async let b = Self.load(AddonClient.kitsu)
        async let c = Self.load(AddonClient.openSubtitles)
        let found = await [a, b, c].compactMap { $0 }
        if addons.isEmpty { addons = found; save() }
    }

    private nonisolated static func load(_ transport: String) async -> Addon? {
        (try? await AddonClient.manifest(transport)).map { Addon(transportUrl: transport, manifest: $0) }
    }

    func install(_ input: String) async throws {
        guard let transport = AddonClient.normalize(input) else { throw URLError(.badURL) }
        add(Addon(transportUrl: transport, manifest: try await AddonClient.manifest(transport)))
    }

    func add(_ addon: Addon) {
        if let i = addons.firstIndex(where: { $0.transportUrl == addon.transportUrl }) { addons[i] = addon }
        else { addons.append(addon) }
        save()
    }

    func setEnabled(_ addon: Addon, _ on: Bool) {
        guard let i = addons.firstIndex(where: { $0.id == addon.id }) else { return }
        addons[i].enabled = on
        save()
    }

    func remove(_ addon: Addon) { addons.removeAll { $0.id == addon.id }; save() }

    func move(from: IndexSet, to: Int) { addons.move(fromOffsets: from, toOffset: to); save() }

    /// Adds what the Stremio account has. Never removes anything and never writes to the account.
    func merge(_ remote: [Addon]) {
        let known = Set(addons.map(\.transportUrl))
        // Stremio's own local addon only exists on a computer.
        let new = remote.filter { !known.contains($0.transportUrl) && !$0.transportUrl.contains("127.0.0.1") }
        guard !new.isEmpty else { return }
        addons += new
        save()
    }

    /// Every profile has its own add-ons.
    func swap(from old: String, to new: String) {
        Files.save(addons, old + "-addons.json")
        let mine = Files.load([Addon].self, new + "-addons.json")
        addons = mine ?? []
        isNew = mine == nil
        save()
    }
    @ObservationIgnored private var isNew = false
    /// Once, for a profile that is used here for the first time.
    func borrow(from profile: String) {
        guard isNew, let theirs = Files.load([Addon].self, profile + "-addons.json") else { return }
        isNew = false
        merge(theirs)
    }

    /// In the first version all profiles had the same add-ons. They stay with this one too.
    func copy(to profile: String) {
        if Files.load([Addon].self, profile + "-addons.json") == nil { Files.save(addons, profile + "-addons.json") }
    }

    private func save() { Files.save(addons, "addons.json") }
}
