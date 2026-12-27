import SwiftUI
import WebKit

/// Installed manga or eBook sources, and where new ones are added.
struct SourcesManager: View {
    var media: SourceRecord.Media
    @State private var store = SourceStore.shared
    @State private var adding = false

    private var mine: [SourceRecord] { store.records.filter { $0.media == media } }
    private var repos: [String] { store.repos.filter { $0.value == media }.map(\.key).sorted() }

    var body: some View {
        List {
            Section {
                Button("Add a repository or website", systemImage: "plus") { adding = true }
            } footer: { SectionNote {
                Text(media == .manga
                    ? "Harbor and Mangayomi repositories and website configs from the desktop work here too."
                    : "Harbor eBook repositories and website configs from the desktop work here too.")
            } }
            .listRowBackground(Theme.surface)
            if !mine.isEmpty {
                Section {
                    ForEach(mine, id: \.key) { r in
                        Toggle(isOn: .init(get: { r.isOn }, set: { store.setOn(r, $0) })) { SourceLabel(name: r.name, icon: r.icon, lang: r.lang) }
                            .swipeActions { Button("Remove", role: .destructive) { store.remove(r) } }
                    }
                } header: { SectionNote { Text("Installed") } } footer: { SectionNote { Text("Swipe left to remove a source.") } }
                .listRowBackground(Theme.surface)
            }
            if !repos.isEmpty {
                Section(header: SectionNote { Text("Repositories") }) {
                    ForEach(repos, id: \.self) { url in
                        NavigationLink { RepoView(media: media, address: url) } label: { Text(URL(string: url)?.host() ?? url).lineLimit(1) }
                    }
                }
                .listRowBackground(Theme.surface)
            }
        }
        .harborList()
        .navigationTitle(media == .manga ? "Manga sources" : "Book sources").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) { AddSource(media: media) }
    }
}

private struct AddSource: View {
    var media: SourceRecord.Media
    @State private var text = ""
    @State private var opened: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/index.json", text: $text, axis: .vertical).lineLimit(1...8)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { SectionNote {
                    Text("The address of a repository, or the text of a website config. A source is a small program by someone else. It runs shut off from the rest of the app, but only add addresses you trust.")
                } }
            }
            .navigationTitle("Add sources").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") { opened = text }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationDestination(item: $opened) { RepoView(media: media, address: $0) }
        }
    }
}

/// What a repository offers.
struct RepoView: View {
    var media: SourceRecord.Media
    var address: String
    @State private var store = SourceStore.shared
    @State private var listing: SourceListing?
    @State private var error: String?
    @State private var query = ""
    @State private var lang = ""
    @State private var busy: Set<String> = []
    @State private var failed: [String: String] = [:]

    private var langs: [String] { Array(Set((listing?.offers ?? []).map(\.lang).filter { !$0.isEmpty })).sorted() }
    private var shown: [SourceOffer] {
        (listing?.offers ?? []).filter { !$0.nsfw && (lang.isEmpty || $0.lang == lang) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }
    private var hidden: Int { listing?.offers.filter(\.nsfw).count ?? 0 }

    var body: some View {
        List {
            if let error { SourceProblem(text: error) { await load() }.listRowBackground(Color.clear) }
            else if let listing {
                if let site = listing.site {
                    Section {
                        let added = store.record(media, site.id) != nil
                        Button(added ? "Added" : "Add \(site.name)", systemImage: added ? "checkmark" : "plus") { store.add(site) }.disabled(added)
                    } footer: { SectionNote { Text(site.baseUrl ?? "") } }
                    .listRowBackground(Theme.surface)
                }
                if langs.count > 1 {
                    Picker("Language", selection: $lang) { Text("All").tag(""); ForEach(langs, id: \.self) { Text($0.uppercased()).tag($0) } }
                        .listRowBackground(Theme.surface)
                }
                ForEach(shown) { o in row(o).listRowBackground(Theme.surface) }
                if hidden > 0 { Text("\(hidden) adult sources are hidden.").font(.footnote).foregroundStyle(Theme.muted).listRowBackground(Color.clear) }
            } else { ProgressView().listRowBackground(Color.clear) }
        }
        .harborList()
        .searchable(text: $query)
        .navigationTitle(listing?.name ?? "Repository").navigationBarTitleDisplayMode(.inline)
        .task { if listing == nil { await load() } }
    }

    private func row(_ o: SourceOffer) -> some View {
        let old = store.record(media, o.id)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                SourceLabel(name: o.name, icon: o.icon, lang: o.lang)
                if let f = failed[o.id] { Text(f).font(.caption).foregroundStyle(Theme.accent) }
            }
            Group {
                if busy.contains(o.id) { ProgressView() }
                else if let old, old.version == o.version { Image(systemName: "checkmark").foregroundStyle(Theme.muted).accessibilityLabel("Installed") }
                else { Button(old == nil ? "Add" : "Update") { install(o) }.buttonStyle(.borderless).foregroundStyle(Theme.accent) }
            }
            .frame(minWidth: 56, minHeight: 36, alignment: .trailing)
        }
    }
    private func install(_ o: SourceOffer) {
        busy.insert(o.id)
        failed[o.id] = nil
        Task {
            do { try await store.install(media, o, repo: listing?.url ?? address) } catch { failed[o.id] = error.localizedDescription }
            busy.remove(o.id)
        }
    }
    private func load() async {
        error = nil
        do { listing = try await store.browse(media, address) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

/// An error of a source, with the ways out of it.
struct SourceProblem: View {
    var text: String
    var retry: () async -> Void
    @State private var check = SiteCheck.shared
    @State private var open: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).foregroundStyle(Theme.accent)
            HStack(spacing: 20) {
                Button("Try again") { Task { await retry() } }
                if let u = check.waiting { Button("Open the site") { open = u } }
            }
            .buttonStyle(.borderless).frame(minHeight: 36)
        }
        .sheet(item: $open, onDismiss: { Task { await retry() } }) { SiteCheckView(url: $0) }
    }
}

private struct SiteCheckView: View {
    var url: URL
    @State private var web = WKWebView(frame: .zero, configuration: {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        return c
    }())
    @Environment(\.dismiss) private var dismiss
    private struct Page: UIViewRepresentable {
        var web: WKWebView
        func makeUIView(context: Context) -> WKWebView { web }
        func updateUIView(_ v: WKWebView, context: Context) {}
    }
    var body: some View {
        NavigationStack {
            Page(web: web).ignoresSafeArea(edges: .bottom)
                .navigationTitle(url.host() ?? "").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { Task { await SiteCheck.shared.finish(url, web); dismiss() } } }
                }
        }
        .onAppear { web.load(URLRequest(url: url)) }
    }
}
