import SwiftUI

struct AddonsView: View {
    @State private var store = AddonStore.shared
    @State private var link = ""
    @State private var asking = false
    @State private var browsing = false
    @State private var error: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                ForEach(store.addons) { a in
                    HStack(spacing: 12) {
                        AddonLabel(addon: a)
                        Toggle("Use \(a.manifest.name)", isOn: .init(get: { a.enabled }, set: { store.setEnabled(a, $0) })).labelsHidden()
                    }
                    .listRowBackground(Theme.surface)
                    .swipeActions {
                        Button("Remove", role: .destructive) { store.remove(a) }
                        if a.manifest.behaviorHints?.configurable == true, let u = AddonClient.url(a.transportUrl, "configure") {
                            Button("Configure") { openURL(u) }
                        }
                    }
                }
                .onMove { store.move(from: $0, to: $1) }
            } footer: { SectionNote {
                Text("Harbor comes with information and subtitle addons only. Which other addons you add is up to you. Addons higher in the list are asked first.")
            } }
            Section {
                Button("Add with a link", systemImage: "link") { asking = true }
                Button("Browse community addons", systemImage: "square.grid.2x2") { browsing = true }
            }
            .listRowBackground(Theme.surface)
        }
        .harborList()
        .navigationTitle("Addons").navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .alert("Add an addon", isPresented: $asking) {
            TextField("https://…/manifest.json", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button("Add") {
                let l = link
                link = ""
                Task { do { try await store.install(l) } catch { self.error = error.localizedDescription } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("The addon was not added", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
        .sheet(isPresented: $browsing) { CommunityView() }
    }
}

private struct AddonLabel: View {
    var addon: Addon
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(addon.manifest.logo, side: 40, mode: .fit, placeholder: "puzzlepiece.extension").frame(width: 40, height: 40).clipShape(.rect(cornerRadius: Theme.radius(8)))
            VStack(alignment: .leading, spacing: 2) {
                Text(addon.manifest.name).font(.subheadline.weight(.semibold))
                if let d = addon.manifest.description { Text(d).font(.caption).foregroundStyle(Theme.muted).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct CommunityView: View {
    @State private var store = AddonStore.shared
    @State private var all: [Addon] = []
    @State private var query = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    var body: some View {
        NavigationStack {
            List(all.filter { query.isEmpty || $0.manifest.name.localizedCaseInsensitiveContains(query) }) { a in
                HStack {
                    AddonLabel(addon: a)
                    if store.addons.contains(where: { $0.transportUrl == a.transportUrl }) {
                        Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel("Installed")
                    } else if a.manifest.behaviorHints?.configurationRequired == true {
                        Button("Set up") { if let u = AddonClient.url(a.transportUrl, "configure") { openURL(u) } }
                    } else { Button("Add") { store.add(a) } }
                }
                .buttonStyle(.bordered)
                .listRowBackground(Theme.surface)
            }
            .harborList()
            .overlay {
                if let error { Message(title: "Could not load", icon: "wifi.slash", text: error) } else if all.isEmpty { ProgressView() }
            }
            .searchable(text: $query)
            .navigationTitle("Community addons").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .task { do { all = try await AddonClient.community() } catch { self.error = error.localizedDescription } }
        }
    }
}
