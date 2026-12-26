import SwiftUI

enum Route: String, Hashable { case addons, settings, calendar, manga, books, music }

struct RootView: View {
    enum Tab: String { case home, search, live, library, more }
    @State private var tab = Tab(rawValue: ProcessInfo.processInfo.environment["HARBOR_TAB"] ?? "") ?? .home
    @State private var player = PlayerController.shared
    @State private var pendingAddon: String?
    #if DEBUG
    @State private var showsDemoBook = false
    #endif
    @State private var installError: String?

    var body: some View {
        TabView(selection: $tab) {
            Page(.home) { HomeView() }.tabItem { Label("Home", systemImage: "house.fill") }.tag(Tab.home)
            Page(.search) { SearchView() }.tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Tab.search)
            Page(.live) { LiveView() }.tabItem { Label("Live TV", systemImage: "antenna.radiowaves.left.and.right") }.tag(Tab.live)
            Page(.library) { LibraryView() }.tabItem { Label("Library", systemImage: "bookmark.fill") }.tag(Tab.library)
            Page(.more) { MoreView() }.tabItem { Label("More", systemImage: "square.grid.2x2.fill") }.tag(Tab.more)
        }
        .fullScreenCover(isPresented: $player.isPresented) { PlayerView() }
        #if DEBUG
        .task {
            guard Smoke.demoBook != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            showsDemoBook = true
        }
        .fullScreenCover(isPresented: $showsDemoBook) {
            if let f = Smoke.demoBook { BookReader(target: .file(f, nil), listen: true) }
        }
        #endif
        .onOpenURL { url in
            // A web page can open these links, so nothing is installed before the user agrees.
            guard ["stremio", "harbor"].contains(url.scheme ?? ""), url.path.lowercased().hasSuffix("manifest.json") else { return }
            pendingAddon = url.absoluteString
        }
        .alert("Install this addon?", isPresented: .init(get: { pendingAddon != nil }, set: { if !$0 { pendingAddon = nil } }),
               presenting: pendingAddon) { link in
            Button("Install") {
                Task { do { try await AddonStore.shared.install(link) } catch { installError = error.localizedDescription } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("From \(URL(string: $0)?.host() ?? "an unknown site")") }
        .alert("The addon was not installed", isPresented: .init(get: { installError != nil }, set: { if !$0 { installError = nil } })) {
            Button("OK") {}
        } message: { Text(installError ?? "") }
    }
}

/// One tab with its own navigation stack.
private struct Page<Content: View>: View {
    @State private var path: NavigationPath
    private let content: Content

    init(_ tab: RootView.Tab, @ViewBuilder _ content: () -> Content) {
        var p = NavigationPath()
        #if DEBUG
        // scripts/smoke.sh opens screens this way to photograph them.
        let env = ProcessInfo.processInfo.environment
        if env["HARBOR_TAB"] == tab.rawValue, let open = env["HARBOR_OPEN"], !open.isEmpty, open != "reader" {
            if let r = Route(rawValue: open) { p.append(r) }
            else { p.append(Meta(id: open, type: env["HARBOR_TYPE"] ?? "movie", name: "")) }
        }
        #endif
        _path = State(initialValue: p)
        self.content = content()
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationDestination(for: Meta.self) { DetailView(preview: $0) }
                .navigationDestination(for: CatalogRef.self) { CatalogView(ref: $0) }
                .navigationDestination(for: Route.self) { r in
                    switch r {
                    case .addons: AddonsView()
                    case .settings: SettingsView()
                    case .calendar: CalendarView()
                    case .manga: MangaHomeView()
                    case .books: BooksView()
                    case .music: MusicView()
                    }
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) { NarratorBar(); MiniPlayer() } }
    }
}

struct MoreView: View {
    var body: some View {
        List {
            Section {
                row("Manga", "book.pages", .manga)
                row("Books", "books.vertical", .books)
                row("Music", "music.note", .music)
            }
            Section {
                row("Calendar", "calendar", .calendar)
                row("Addons", "puzzlepiece.extension", .addons)
                row("Settings", "gearshape", .settings)
            }
        }
        .harborList()
        .navigationTitle("More").navigationBarTitleDisplayMode(.inline)
    }
    private func row(_ title: String, _ icon: String, _ route: Route) -> some View {
        NavigationLink(value: route) { Label(title, systemImage: icon).frame(minHeight: 34) }.listRowBackground(Theme.surface)
    }
}
