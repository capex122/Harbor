import Observation
import SwiftUI

/// One of the desktop's themes (src/lib/theme.ts): its colours, and a menu, shapes and titles in its style that fit a
/// phone and an iPad.
struct Look: Identifiable, Sendable {
    enum Menu: Sendable {
        /// The bar iOS draws.
        case system
        /// MinUI's floating row of icon buttons, with every section in it.
        case dock
        /// A floating capsule that names the open section.
        case pill
        /// A flat bar with a line over the open section.
        case bar
        /// Icons only; the open one glows.
        case icons
    }
    enum Titles: Sendable { case plain, crisp, serif, marked, tag, caps }
    enum Backdrop: Sendable { case plain, top(Color, Color), aurora, gingham }

    var id: String
    var name: String
    var blurb: String
    var canvas, surface, elevated, raised, ink, muted, subtle, edge, accent: Color
    /// Text on the accent colour.
    var onAccent: Color
    var isLight = false
    var backdrop = Backdrop.plain
    var menu = Menu.system
    /// Width of the menu at the side of an iPad; nil keeps the menu at the bottom there as well.
    var side: CGFloat?
    var titles = Titles.plain
    var heading = Font.Design.default
    var text: Font.Design?
    /// Factor for the corners of pictures and cards.
    var corners: CGFloat = 1
    var button: CGFloat = 999
    var chip: CGFloat = 999
    /// The main button takes the text colour instead of the accent.
    var inkButton = true
    /// The banner is a card with a margin instead of filling the width.
    var cardHero = false
    var outlined = false
    var shadows = false

    init(_ id: String, _ name: String, _ blurb: String, canvas: String, surface: String, elevated: String, raised: String,
         ink: String, muted: String, subtle: String, edge: Color, accent: String, onAccent: Color, _ design: (inout Look) -> Void = { _ in }) {
        self.id = id
        self.name = name
        self.blurb = blurb
        self.canvas = Color(hex: canvas)
        self.surface = Color(hex: surface)
        self.elevated = Color(hex: elevated)
        self.raised = Color(hex: raised)
        self.ink = Color(hex: ink)
        self.muted = Color(hex: muted)
        self.subtle = Color(hex: subtle)
        self.edge = edge
        self.accent = Color(hex: accent)
        self.onAccent = onAccent
        design(&self)
    }

    static let harbor = Look("harbor", "Harbor", "Cool grey with a warm accent. Harbor's first look.",
                             canvas: "#111213", surface: "#1a1b1d", elevated: "#252728", raised: "#313234", ink: "#f4f5f7", muted: "#a3a4a6", subtle: "#8d8e90",
                             edge: .white.opacity(0.09), accent: "#f4a25c", onAccent: .black) {
        $0.button = 14
        $0.inkButton = false
        $0.heading = .serif
    }
    static let minui = Look("minui", "MinUI", "Light and crisp, with a floating icon menu.",
                            canvas: "#f6f6f7", surface: "#ffffff", elevated: "#ffffff", raised: "#ececee", ink: "#0a0a0c", muted: "#3f3f46", subtle: "#71717a",
                            edge: .black.opacity(0.1), accent: "#0d7c66", onAccent: .white) {
        $0.isLight = true
        $0.backdrop = .top(.white, Color(hex: "#ececef"))
        $0.menu = .dock
        $0.titles = .crisp
        $0.corners = 1.25
        $0.cardHero = true
        $0.outlined = true
        $0.shadows = true
    }
    static let minuiDark = Look("minui-dark", "MinUI Dark", "MinUI after dark. Same floating dock, deep charcoal.",
                                canvas: "#101014", surface: "#17171c", elevated: "#1e1e25", raised: "#26262e", ink: "#f4f4f5", muted: "#a1a1aa", subtle: "#7b7b84",
                                edge: .white.opacity(0.12), accent: "#14b8a6", onAccent: .white) {
        $0.backdrop = .top(Color(hex: "#1c1c22"), Color(hex: "#0c0c0f"))
        $0.menu = .dock
        $0.titles = .crisp
        $0.corners = 1.25
        $0.cardHero = true
        $0.outlined = true
    }
    static let void = Look("void", "Harbor Void", "Near black, clear type, and a menu that stays out of the way.",
                           canvas: "#060607", surface: "#0d0d0f", elevated: "#141416", raised: "#1c1c1f", ink: "#f3f3f5", muted: "#b4b4ba", subtle: "#7c7c84",
                           edge: .white.opacity(0.13), accent: "#ececf0", onAccent: .black) {
        $0.menu = .icons
        $0.side = 72
        $0.titles = .crisp
        $0.corners = 1.2
        $0.cardHero = true
    }
    static let aurora = Look("aurora", "Aurora", "Glass over a blue sky.",
                             canvas: "#06112a", surface: "#101b33", elevated: "#182239", raised: "#212b41", ink: "#f4f9ff", muted: "#c7d8ee", subtle: "#7d96bd",
                             edge: .white.opacity(0.18), accent: "#7cd6ff", onAccent: .black) {
        $0.backdrop = .aurora
        $0.menu = .pill
        $0.titles = .crisp
        $0.corners = 1.25
        $0.cardHero = true
        $0.outlined = true
    }
    static let stremio = Look("stremio", "Stremio", "Purple accent on indigo, with a narrow icon menu.",
                              canvas: "#0c0b11", surface: "#181434", elevated: "#1f1b3f", raised: "#2a2358", ink: "#e7e7e8", muted: "#9e9da0", subtle: "#76757c",
                              edge: .white.opacity(0.14), accent: "#7b5bf5", onAccent: .white) {
        $0.backdrop = .top(Color(hex: "#0c0b11"), Color(hex: "#1a173e"))
        $0.menu = .icons
        $0.side = 72
        $0.corners = 0.75
        $0.inkButton = false
    }
    static let kawaii = Look("kawaii", "Kawaii", "Pink gingham over cream. Sweet and soft.",
                             canvas: "#fdefe0", surface: "#fffaf5", elevated: "#ffffff", raised: "#fdeef3", ink: "#6b4a3c", muted: "#8a6a5c", subtle: "#a5867a",
                             edge: Color(hex: "#f090ae").opacity(0.45), accent: "#d9628a", onAccent: .white) {
        $0.isLight = true
        $0.backdrop = .gingham
        $0.menu = .pill
        $0.titles = .tag
        $0.heading = .rounded
        $0.text = .rounded
        $0.corners = 1.6
        $0.inkButton = false
        $0.cardHero = true
        $0.outlined = true
    }
    static let nord = Look("nord", "Nord", "Cool grey-blue. Arctic and crisp.",
                           canvas: "#2e3440", surface: "#353a47", elevated: "#3b4252", raised: "#434c5e", ink: "#eceff4", muted: "#d8dee9", subtle: "#a3adbb",
                           edge: Color(hex: "#4c566a").opacity(0.7), accent: "#88c0d0", onAccent: .black) {
        $0.backdrop = .top(Color(hex: "#3b4252"), Color(hex: "#2e3440"))
        $0.menu = .icons
        $0.side = 200
        $0.titles = .crisp
        $0.cardHero = true
    }
    static let crunchy = Look("crunchy", "Crunchy", "Charcoal and black with a spice-orange accent and sharp corners.",
                              canvas: "#000000", surface: "#151515", elevated: "#272727", raised: "#414141", ink: "#ffffff", muted: "#bbbbbb", subtle: "#8c8c8c",
                              edge: .white.opacity(0.1), accent: "#ff640a", onAccent: .black) {
        $0.menu = .bar
        $0.titles = .marked
        $0.corners = 0
        $0.button = 0
        $0.chip = 0
        $0.inkButton = false
    }
    static let forest = Look("forest", "Forest", "Quiet, muted greens.",
                             canvas: "#0d140d", surface: "#151d15", elevated: "#1d271d", raised: "#283428", ink: "#f1f7f0", muted: "#a4aea2", subtle: "#7f8a7d",
                             edge: Color(hex: "#394739").opacity(0.7), accent: "#7bd77f", onAccent: .black) {
        $0.backdrop = .top(Color(hex: "#1b2a1c"), Color(hex: "#0d140d"))
        $0.menu = .icons
        $0.side = 200
        $0.titles = .serif
        $0.heading = .serif
        $0.cardHero = true
    }
    static let royal = Look("royal", "Royal", "Deep navy with a warm orange accent.",
                            canvas: "#0c1118", surface: "#141a24", elevated: "#1c2230", raised: "#262d3d", ink: "#f5f6fa", muted: "#b8bcca", subtle: "#838a9c",
                            edge: Color(hex: "#2e3647"), accent: "#f08032", onAccent: .black) {
        $0.menu = .bar
        $0.titles = .serif
        $0.heading = .serif
        $0.button = 10
        $0.chip = 10
        $0.inkButton = false
        $0.cardHero = true
        $0.outlined = true
    }
    static let dracula = Look("dracula", "Dracula", "Violet on graphite, bold accents.",
                              canvas: "#282a36", surface: "#21222c", elevated: "#44475a", raised: "#565969", ink: "#f8f8f2", muted: "#d6d6d0", subtle: "#8b99c7",
                              edge: Color(hex: "#6272a4").opacity(0.55), accent: "#bd93f9", onAccent: .black) {
        $0.menu = .pill
        $0.side = 200
        $0.titles = .crisp
        $0.inkButton = false
        $0.cardHero = true
    }
    static let noir = Look("noir", "Noir", "Pure black and white. Clean.",
                           canvas: "#000000", surface: "#070707", elevated: "#121212", raised: "#1f1f1f", ink: "#f5f5f5", muted: "#9a9a9a", subtle: "#767676",
                           edge: .white.opacity(0.12), accent: "#ffffff", onAccent: .black) {
        $0.menu = .bar
        $0.titles = .caps
        $0.corners = 0.5
        $0.button = 4
        $0.chip = 4
        $0.outlined = true
    }
    static let velvet = Look("velvet", "Velvet", "Eggplant, champagne gold and serif. Old theatre, late night.",
                             canvas: "#160c1b", surface: "#1f1226", elevated: "#2b1934", raised: "#382242", ink: "#f6efe3", muted: "#c4b6a2", subtle: "#94867c",
                             edge: Color(hex: "#d4b562").opacity(0.22), accent: "#d4b562", onAccent: .black) {
        $0.backdrop = .top(Color(hex: "#3a1f44"), Color(hex: "#0c0610"))
        $0.menu = .icons
        $0.side = 200
        $0.titles = .serif
        $0.heading = .serif
        $0.text = .serif
        $0.corners = 0.6
        $0.inkButton = false
        $0.outlined = true
    }
    static let all = [harbor, minui, minuiDark, void, aurora, stremio, kawaii, nord, crunchy, forest, royal, dracula, noir, velvet]
}

@Observable
final class LookStore: @unchecked Sendable {
    static let shared = LookStore()
    var look: Look { didSet { UserDefaults.standard.set(look.id, forKey: "look") } }
    private init() {
        var id = UserDefaults.standard.string(forKey: "look")
        #if DEBUG
        if let t = ProcessInfo.processInfo.environment["HARBOR_THEME"] { id = t }
        #endif
        look = Look.all.first { $0.id == id } ?? .harbor
    }
}

/// What lies behind every screen. Drawn once, never animated.
struct Backdrop: View {
    var look: Look?
    var body: some View {
        let l = look ?? Theme.look, base = look == nil ? Theme.canvas : l.canvas
        ZStack {
            base
            switch l.backdrop {
            case .plain: EmptyView()
            case .top(let from, let to): LinearGradient(colors: [from, l.canvas, to], startPoint: .top, endPoint: .bottom)
            case .aurora:
                LinearGradient(colors: [Color(hex: "#14397f"), Color(hex: "#0a1c4e"), Color(hex: "#050d28")], startPoint: .top, endPoint: .bottom)
                EllipticalGradient(colors: [Color(hex: "#2e7fd6").opacity(0.8), .clear], center: .init(x: 0.2, y: 0), startRadiusFraction: 0, endRadiusFraction: 0.55)
                EllipticalGradient(colors: [Color(hex: "#5e36b8").opacity(0.7), .clear], center: .init(x: 0.85, y: 1), startRadiusFraction: 0, endRadiusFraction: 0.6)
            case .gingham:
                Canvas { c, size in
                    let pink = GraphicsContext.Shading.color(Color(hex: "#fbd8e2").opacity(0.42)), step: CGFloat = look == nil ? 22 : 9
                    for x in stride(from: 0, to: size.width, by: step * 2) { c.fill(Path(CGRect(x: x, y: 0, width: step, height: size.height)), with: pink) }
                    for y in stride(from: 0, to: size.height, by: step * 2) { c.fill(Path(CGRect(x: 0, y: y, width: size.width, height: step)), with: pink) }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Title of a row or a part of a page.
struct RowTitle: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Group {
            switch Theme.look.titles {
            case .plain: Text(text).font(.headline)
            case .crisp: Text(text).font(.title3.weight(.semibold))
            case .serif: Text(text).font(.system(.title3, design: .serif).weight(.medium)).foregroundStyle(Theme.look.id == Look.velvet.id ? Theme.accent : Theme.ink)
            case .marked: HStack(spacing: 8) { Rectangle().fill(Theme.accent).frame(width: 4, height: 18); Text(text).font(.headline.weight(.heavy)) }
            case .caps: Text(text).font(.footnote.weight(.bold)).textCase(.uppercase).kerning(2.2)
            case .tag:
                Text(text).font(.subheadline.weight(.bold)).padding(.horizontal, 14).padding(.vertical, 5)
                    .background(Theme.elevated, in: .capsule).overlay { Capsule().stroke(Theme.accent, lineWidth: 1.5) }
            }
        }
        .lineLimit(1).accessibilityAddTraits(.isHeader)
    }
}
