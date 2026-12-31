import Observation
import SwiftUI

/// Which section is open. Menus other than the system's can lead straight to a page under More.
@MainActor @Observable
final class Navigator {
    static let shared = Navigator()
    enum Tab: String, CaseIterable { case home, search, live, library, more }
    var tab: Tab
    private var paths: [Tab: NavigationPath] = [:]
    /// The page under More that the menu opened.
    private var section: Route?
    /// Changes with the profile.
    private(set) var visit = 0
    func restart() {
        paths = [:]
        section = nil
        tab = Tab.allCases.first { Access.allows($0) } ?? .more
        visit += 1
    }

    private init() {
        let env = ProcessInfo.processInfo.environment
        tab = Tab(rawValue: env["HARBOR_TAB"] ?? "") ?? .home
        #if DEBUG
        // scripts/photos.sh opens screens this way to photograph them.
        if let open = env["HARBOR_OPEN"], !open.isEmpty, Smoke.demo == nil {
            var p = NavigationPath()
            if let r = Route(rawValue: open) { p.append(r); if tab == .more { section = r } } else { p.append(Meta(id: open, type: env["HARBOR_TYPE"] ?? "movie", name: "")) }
            paths[tab] = p
        }
        #endif
    }
    func path(_ t: Tab) -> Binding<NavigationPath> {
        Binding { self.paths[t] ?? NavigationPath() } set: { p in
            self.paths[t] = p
            if t == .more, p.isEmpty { self.section = nil }
        }
    }
    /// More stands for every page the menu has no entry for.
    func isOpen(_ i: MenuItem, in menu: [MenuItem]) -> Bool {
        guard tab == i.tab else { return false }
        return i.tab != .more || section == i.route || (i.route == nil && !menu.contains { $0.route != nil && $0.route == section })
    }
    func open(_ i: MenuItem, in menu: [MenuItem]) {
        if i.route != nil || isOpen(i, in: menu) || (i.tab == .more && section != nil) {
            var p = NavigationPath()
            if let r = i.route { p.append(r) }
            paths[i.tab] = p
            if i.tab == .more { section = i.route }
        }
        tab = i.tab
    }
}

struct MenuItem: Identifiable, Hashable {
    var title: String
    var icon: String
    var tab: Navigator.Tab
    var route: Route?
    var id: String { title }

    static let main = [
        MenuItem(title: "Home", icon: "house.fill", tab: .home), MenuItem(title: "Search", icon: "magnifyingglass", tab: .search),
        MenuItem(title: "Live TV", icon: "antenna.radiowaves.left.and.right", tab: .live), MenuItem(title: "Library", icon: "bookmark.fill", tab: .library),
        MenuItem(title: "More", icon: "square.grid.2x2.fill", tab: .more),
    ]
    @MainActor static var shownMain: [MenuItem] { main.filter { Access.allows($0) } }
    @MainActor static var shown: [MenuItem] { all.filter { Access.allows($0) } }
    /// Every section, for menus with room for them.
    static let all = Array(main.prefix(4)) + [
        MenuItem(title: "Manga", icon: "book.pages.fill", tab: .more, route: .manga), MenuItem(title: "Books", icon: "books.vertical.fill", tab: .more, route: .books),
        MenuItem(title: "Music", icon: "music.note", tab: .more, route: .music), MenuItem(title: "Calendar", icon: "calendar", tab: .more, route: .calendar),
        MenuItem(title: "Settings", icon: "gearshape.fill", tab: .more, route: .settings), MenuItem(title: "More", icon: "square.grid.2x2.fill", tab: .more),
    ]
}

/// The menu at the bottom, in the style of the theme. The system's own bar is used when the theme has none.
struct BottomMenu: View {
    @State private var nav = Navigator.shared
    @State private var typing = false
    var body: some View {
        VStack(spacing: 0) {
            if !typing {
                switch Theme.look.menu {
                case .system: EmptyView()
                case .dock: dock
                case .pill: pill
                case .bar: bar
                case .icons: icons
                }
            }
        }
        .fontDesign(Theme.look.text)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in typing = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in typing = false }
    }
    private func button(_ i: MenuItem, in menu: [MenuItem], @ViewBuilder _ label: (Bool) -> some View) -> some View {
        let on = nav.isOpen(i, in: menu), content = label(on)
        return Button { nav.open(i, in: menu) } label: { content.contentShape(.rect) }
            .buttonStyle(.plain).accessibilityLabel(i.title).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var dock: some View {
        ViewThatFits(in: .horizontal) {
            dockRow
            ScrollViewReader { r in
                ScrollView(.horizontal) { dockRow }.scrollIndicators(.hidden)
                    .onAppear { if let i = MenuItem.shown.first(where: { nav.isOpen($0, in: MenuItem.shown) }) { r.scrollTo(i.id, anchor: .center) } }
            }
        }
        .background(Theme.surface.opacity(0.96)).clipShape(.rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).stroke(Theme.edge) }
        .shadow(color: .black.opacity(Theme.look.isLight ? 0.16 : 0.45), radius: 16, y: 8)
        .padding(.horizontal, 14).padding(.bottom, 4)
    }
    private var dockRow: some View {
        HStack(spacing: 6) {
            ForEach(MenuItem.shown) { i in
                button(i, in: MenuItem.shown) { on in
                    VStack(spacing: 4) {
                        Image(systemName: i.icon).font(.system(size: 17, weight: .medium)).foregroundStyle(on ? Theme.look.onAccent : Theme.muted)
                            .frame(width: 44, height: 44).background(on ? Theme.accent : Theme.elevated, in: .rect(cornerRadius: 14))
                            .overlay { RoundedRectangle(cornerRadius: 14).stroke(on ? .clear : Theme.edge) }
                        Circle().fill(on ? Theme.accent : .clear).frame(width: 5, height: 5)
                    }
                }
                .id(i.id)
            }
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 5)
    }
    private var pill: some View {
        HStack(spacing: 2) {
            ForEach(MenuItem.shownMain) { i in
                button(i, in: MenuItem.shownMain) { on in
                    HStack(spacing: 7) {
                        Image(systemName: i.icon).font(.system(size: 17, weight: .medium))
                        if on { Text(i.title).font(.footnote.weight(.semibold)).lineLimit(1).fixedSize() }
                    }
                    .foregroundStyle(on ? Theme.look.onAccent : Theme.muted)
                    .padding(.horizontal, on ? 16 : 0).frame(minWidth: 50, minHeight: 46)
                    .background(on ? Theme.accent : .clear, in: .capsule)
                }
            }
        }
        .padding(6)
        .background(Theme.surface.opacity(0.94), in: .capsule).overlay { Capsule().stroke(Theme.edge) }
        .shadow(color: .black.opacity(Theme.look.isLight ? 0.14 : 0.4), radius: 14, y: 6)
        .frame(maxWidth: .infinity).padding(.bottom, 4)
        .animation(.snappy(duration: 0.25), value: nav.tab)
    }
    private var bar: some View {
        let words = Theme.look.id == Look.noir.id
        return HStack(spacing: 0) {
            ForEach(MenuItem.shownMain) { i in
                button(i, in: MenuItem.shownMain) { on in
                    VStack(spacing: 4) {
                        Rectangle().fill(on ? Theme.accent : .clear).frame(height: 2)
                        Spacer(minLength: 0)
                        if !words { Image(systemName: i.icon).font(.system(size: 18)) }
                        Text(i.title).font(words ? .footnote.weight(on ? .bold : .regular) : .caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(on ? (words ? Theme.ink : Theme.accent) : Theme.muted).frame(maxWidth: .infinity).frame(height: 54)
                }
            }
        }
        .background { Theme.surface.ignoresSafeArea(edges: .bottom) }
        .overlay(alignment: .top) { Theme.edge.frame(height: 1) }
    }
    private var icons: some View {
        HStack(spacing: 0) {
            ForEach(MenuItem.shownMain) { i in
                button(i, in: MenuItem.shownMain) { on in
                    Image(systemName: i.icon).font(.system(size: 19, weight: .medium)).foregroundStyle(on ? Theme.accent : Theme.subtle)
                        .frame(width: 52, height: 40).background(on ? Theme.accent.opacity(0.16) : .clear, in: .rect(cornerRadius: Theme.radius(14)))
                        .frame(maxWidth: .infinity).frame(height: 52)
                }
            }
        }
        .background { Theme.surface.ignoresSafeArea(edges: .bottom) }
        .overlay(alignment: .top) { Theme.edge.frame(height: 1) }
    }
}

/// The desktop's menu at the side, for the width of an iPad.
struct SideMenu: View {
    var width: CGFloat
    @State private var nav = Navigator.shared
    @State private var splash = Splash.shared
    private var isNarrow: Bool { width < 100 }
    var body: some View {
        ScrollView {
            VStack(alignment: isNarrow ? .center : .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image("harbor-mark").resizable().scaledToFit().frame(width: 28, height: 28)
                        .opacity(splash.isFlying ? 0 : 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { splash.harbor = $0 }
                    if !isNarrow { Text("Harbor").font(.system(.title3, design: Theme.look.heading).weight(.semibold)) }
                }
                .foregroundStyle(Theme.look.id == Look.velvet.id ? Theme.accent : Theme.ink).padding(.horizontal, 12).padding(.vertical, 18).accessibilityHidden(true)
                ForEach(MenuItem.shown) { i in
                    let on = nav.isOpen(i, in: MenuItem.shown)
                    Button { nav.open(i, in: MenuItem.shown) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: i.icon).font(.system(size: 17)).frame(width: 24)
                            if !isNarrow { Text(i.title).font(.subheadline.weight(on ? .semibold : .regular)); Spacer(minLength: 0) }
                        }
                        .foregroundStyle(on ? Theme.accent : Theme.muted)
                        .padding(.horizontal, 12).frame(maxWidth: isNarrow ? nil : .infinity, minHeight: 46)
                        .background(on ? Theme.accent.opacity(0.15) : .clear, in: .rect(cornerRadius: Theme.radius(12))).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel(i.title).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
        }
        .scrollIndicators(.hidden)
        .frame(width: width).background { Theme.surface.ignoresSafeArea() }
        .overlay(alignment: .trailing) { Theme.edge.frame(width: 1).ignoresSafeArea() }
        .fontDesign(Theme.look.text)
    }
}
