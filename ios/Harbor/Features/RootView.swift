import SwiftUI

enum Route: String, Hashable { case addons, settings, calendar, manga, books, music, themes }

struct RootView: View {
    typealias Tab = Navigator.Tab
    @State private var nav = Navigator.shared
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var player = PlayerController.shared
    @State private var gate = ProfileGate.shared
    @State private var splash = Splash.shared
    @State private var pendingAddon: String?
    #if DEBUG
    @State private var showsDemo = false
    #endif
    @State private var installError: String?

    private var side: CGFloat? { sizeClass == .regular ? Theme.look.side : nil }

    var body: some View {
        HStack(spacing: 0) {
            if let side { SideMenu(width: side) }
            TabView(selection: $nav.tab) {
                if Access.allows(.home) { Page(.home) { HomeView() }.tabItem { Label("Home", systemImage: "house.fill") }.tag(Tab.home) }
                if Access.allows(.search) { Page(.search) { SearchView() }.tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Tab.search) }
                if Access.allows(.live) { Page(.live) { LiveView() }.tabItem { Label("Live TV", systemImage: "antenna.radiowaves.left.and.right") }.tag(Tab.live) }
                if Access.allows(.library) { Page(.library) { LibraryView() }.tabItem { Label("Library", systemImage: "bookmark.fill") }.tag(Tab.library) }
                Page(.more) { MoreView() }.tabItem { Label("More", systemImage: "square.grid.2x2.fill") }.tag(Tab.more)
            }
            // Another profile starts with nothing of the last one on the screen.
            .id(nav.visit)
        }
        .accessibilityHidden(gate.isOpen || gate.isTimeUp)
        .overlay {
            if gate.isTimeUp { TimeUpView().transition(.opacity) }
            if gate.isOpen { ProfilePicker().transition(.opacity) }
            if !splash.isDone { SplashView() }
        }
        .asksNames()
        .preferredColorScheme(Theme.scheme)
        .tint(Theme.accent)
        .fontDesign(Theme.look.text)
        .foregroundStyle(Theme.ink)
        .fullScreenCover(isPresented: $player.isPresented) { PlayerView() }
        #if DEBUG
        .task {
            guard Smoke.demo != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            showsDemo = true
        }
        .fullScreenCover(isPresented: $showsDemo) {
            DemoScreen()
        }
        #endif
        .onOpenURL { url in
            // A web page can open these links, so nothing is installed before the user agrees.
            guard Access.allows(.addons), !gate.isOpen, ["stremio", "harbor"].contains(url.scheme ?? ""), url.path.lowercased().hasSuffix("manifest.json") else { return }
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
    private let tab: Navigator.Tab
    private let content: Content
    @State private var nav = Navigator.shared
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var hidesBar: Bool { Theme.look.menu != .system }

    init(_ tab: Navigator.Tab, @ViewBuilder _ content: () -> Content) {
        self.tab = tab
        self.content = content()
    }

    var body: some View {
        NavigationStack(path: nav.path(tab)) {
            content.toolbar(hidesBar ? .hidden : .automatic, for: .tabBar)
                .navigationDestination(for: Meta.self) { DetailView(preview: $0).toolbar(hidesBar ? .hidden : .automatic, for: .tabBar) }
                .navigationDestination(for: CatalogRef.self) { CatalogView(ref: $0).toolbar(hidesBar ? .hidden : .automatic, for: .tabBar) }
                .navigationDestination(for: Route.self) { r in
                    Group {
                        if !Access.allows(r) { Message(title: "Not available", icon: "lock", text: "This profile cannot open this section.") }
                        else { switch r {
                        case .addons: AddonsView()
                        case .settings: SettingsView()
                        case .calendar: CalendarView()
                        case .manga: MangaHomeView()
                        case .books: BooksView()
                        case .music: MusicView()
                        case .themes: ThemesView()
                        } }
                    }
                    .toolbar(hidesBar ? .hidden : .automatic, for: .tabBar)
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                NarratorBar()
                MiniPlayer()
                if sizeClass != .regular || Theme.look.side == nil { BottomMenu() }
            }
        }
    }
}

struct MoreView: View {
    @State private var sync = HarborSync.shared
    @State private var account = HarborAccount.shared
    var body: some View {
        List {
            if let p = sync.profile, account.isSignedIn || sync.profiles.count > 1 {
                Button { ProfileGate.shared.open() } label: {
                    HStack(spacing: 14) {
                        ProfileFace(name: p.name, avatar: p.avatar, color: p.color, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.headline).foregroundStyle(Theme.ink)
                            Text("Switch profile").font(.subheadline).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Image(systemName: "person.2").foregroundStyle(Theme.muted)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).listRowBackground(Theme.surface)
            }
            Section {
                row("Manga", "book.pages", .manga)
                row("Books", "books.vertical", .books)
                row("Music", "music.note", .music)
            }
            Section {
                row("Calendar", "calendar", .calendar)
                row("Addons", "puzzlepiece.extension", .addons)
                row("Themes", "paintpalette", .themes)
                row("Settings", "gearshape", .settings)
            }
        }
        .harborList()
        .navigationTitle("More").navigationBarTitleDisplayMode(.inline)
    }
    @ViewBuilder private func row(_ title: String, _ icon: String, _ route: Route) -> some View {
        if Access.allows(route) { NavigationLink(value: route) { Label(title, systemImage: icon).frame(minHeight: 34) }.listRowBackground(Theme.surface) }
    }
}
