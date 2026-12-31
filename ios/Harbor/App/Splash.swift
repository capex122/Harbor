import Observation
import SwiftUI

/// The desktop's startup animation: the boat sails in from the right and leaves the word behind it
/// (src/lib/boot-splash/timeline.ts). Times are in milliseconds.
enum Sail {
    static let arrival = 1100.0, end = 76 * 1100.0 / 74
    static let fold = 150.0, flight = 520.0, fade = 280.0, rockCycle = 1000.0
    /// The sizes of the resting logo. A narrow screen gets the smaller one.
    struct Lockup {
        var mark: CGFloat, gap: CGFloat, word: CGSize, drop: CGFloat
        init(width: CGFloat) {
            let k: CGFloat = width <= 500 ? 2 / 3 : 1
            (mark, gap, word, drop) = (96 * k, 4.8 * k, CGSize(width: 344.83 * k, height: 105.6 * k), 4.8 * k)
        }
        var total: CGFloat { mark + gap + word.width }
        var height: CGFloat { word.height + drop }
    }
    private static let boats: [(tint: String?, start: Double)] = [("#ff00ff", 0), ("#8200ff", 5), ("#0065ff", 10), ("#00efff", 15), ("#00ff33", 20), (nil, 15)]
    private static let words: [(tint: String?, start: Double)] = [("#ff00ff", 0), ("#8200ff", 2), ("#0065ff", 4), ("#00efff", 6), ("#00ff33", 8), ("#f3ff00", 10), ("#ff0000", 12), (nil, 14)]
    private static let boatEase = UnitCurve.bezier(startControlPoint: .init(x: 0.333, y: 0), endControlPoint: .init(x: 0.667, y: 1))
    private static let wordEase = UnitCurve.bezier(startControlPoint: .init(x: 0.333, y: 0), endControlPoint: .init(x: 0.348, y: 1))
    static let flightEase = UnitCurve.bezier(startControlPoint: .init(x: 0.65, y: 0), endControlPoint: .init(x: 0.35, y: 1))
    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    struct Boat { var tint: String?; var x: CGFloat; var y: CGFloat; var scale: CGFloat; var opacity: Double }
    struct Word { var tint: String?; var x: CGFloat; var opacity: Double }
    struct Pose { var boats: [Boat]; var words: [Word]; var edge: CGFloat }
    static func pose(_ t: Double, _ l: Lockup) -> Pose {
        let f = t * 74 / arrival, out = 1 - clamp((f - 66) / 10)
        let boats = boats.map { b in
            let local = f - b.start, e = boatEase.value(at: clamp(local / 60))
            return Boat(tint: b.tint, x: 0.4 * l.total * (1 - e), y: 0.036 * l.total * (1 - e), scale: 1.66 - 0.66 * e,
                        opacity: b.tint == nil ? boatEase.value(at: clamp((local - 10) / 49)) : clamp(local / 10) * 0.1 * out)
        }
        let lead = boats[boats.count - 1]
        let words = words.map { w in
            let local = f - w.start, e = wordEase.value(at: clamp(local / 60))
            return Word(tint: w.tint, x: -0.352 * l.total * (1 - e), opacity: w.tint == nil ? clamp((f - 40) / 20) : local >= 0 ? 0.2 * out : 0)
        }
        return Pose(boats: boats, words: words, edge: max(0, lead.x + l.mark / 2 * (lead.scale - 1)))
    }
    /// The boat at anchor, while something is still loading.
    static func rock(_ t: Double, _ l: Lockup) -> (y: CGFloat, degrees: Double) {
        let swing = 1 - cos(2 * .pi * t / rockCycle)
        return (0.03 * l.mark * swing, -1.5 * swing)
    }
}

@MainActor @Observable
final class Splash {
    static let shared = Splash()
    private(set) var isDone: Bool
    /// The logo of the side menu, which the boat sails to.
    var harbor: CGRect?
    /// The menu leaves its place free until the boat has arrived.
    private(set) var isFlying = false
    /// scripts/photos.sh stops the animation at this time.
    @ObservationIgnored let still: Double?

    init() {
        let env = ProcessInfo.processInfo.environment
        still = env["HARBOR_SPLASH"].flatMap(Double.init)
        isDone = still == nil && env.keys.contains { $0.hasPrefix("HARBOR_") }
    }
    func fly() { isFlying = true }
    func finish() { isFlying = false; isDone = true }
}

struct SplashView: View {
    @State private var splash = Splash.shared
    @State private var addons = AddonStore.shared
    @State private var began = Date()
    /// When the boat leaves, and where it goes.
    @State private var leaving: (at: Date, to: CGRect?)?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { g in
            let frame = g.frame(in: .global)
            TimelineView(.animation) { c in
                let now = splash.still ?? (still ? Sail.end : c.date.timeIntervalSince(began) * 1000)
                let left = leaving.map { c.date.timeIntervalSince($0.at) * 1000 }
                Canvas { ctx, size in draw(&ctx, size, now, left, frame.origin) }
                    .background { Theme.canvas.opacity(left.map { 1 - Sail.clamp(($0 - (leaving?.to == nil ? 0 : Sail.fold)) / Sail.fade) } ?? 1) }
            }
        }
        .ignoresSafeArea()
        .contentShape(.rect)
        .onTapGesture { leave() }
        .accessibilityElement().accessibilityLabel("Harbor")
        .task {
            guard splash.still == nil else { return }
            try? await Task.sleep(for: .milliseconds(still ? 400 : Sail.end + 220))
            // The first start fetches the catalogs; the boat rocks meanwhile, but never holds the user up for long.
            for _ in 0..<30 where addons.addons.isEmpty && addons.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
            leave()
        }
    }
    private func leave() {
        guard leaving == nil, splash.still == nil else { return }
        let to = still || ProfileGate.shared.isOpen ? nil : splash.harbor
        if to != nil { splash.fly() }
        leaving = (Date(), to)
        Task {
            try? await Task.sleep(for: .milliseconds(to == nil ? Sail.fade : Sail.fold + Sail.flight))
            splash.finish()
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ t: Double, _ left: Double?, _ origin: CGPoint) {
        let l = Sail.Lockup(width: size.width), p = Sail.pose(min(t, Sail.end), l)
        let at = CGPoint(x: (size.width - l.total) / 2, y: (size.height - l.height) / 2)
        let markSize = CGSize(width: l.mark, height: l.mark * 642.88 / 700)
        var rest = CGRect(x: at.x, y: at.y + (l.height - markSize.height) / 2, width: markSize.width, height: markSize.height)
        var word = 1.0
        if let left {
            if let to = leaving?.to {
                word = 1 - Sail.clamp(left / Sail.fold)
                let e = Sail.flightEase.value(at: Sail.clamp((left - Sail.fold) / Sail.flight))
                let end = to.offsetBy(dx: -origin.x, dy: -origin.y)
                func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
                rest = CGRect(x: mix(rest.minX, end.minX), y: mix(rest.minY, end.minY), width: mix(rest.width, end.width), height: mix(rest.height, end.height))
            } else { ctx.opacity = 1 - Sail.clamp(left / Sail.fade) }
        }
        func image(_ name: String, _ tint: String?) -> GraphicsContext.ResolvedImage {
            var i = ctx.resolve(Image(name).renderingMode(.template))
            i.shading = .color(tint.map { Color(hex: $0) } ?? Theme.ink)
            return i
        }
        var behind = ctx
        // The word appears from behind the boat.
        behind.clip(to: Path(CGRect(x: at.x + l.mark + p.edge, y: 0, width: size.width, height: size.height)))
        for w in p.words where w.opacity * word > 0 {
            behind.opacity = ctx.opacity * w.opacity * word
            behind.draw(image("harbor-word", w.tint), in: CGRect(x: at.x + l.mark + l.gap + w.x, y: at.y + l.drop, width: l.word.width, height: l.word.height))
        }
        let rock = t > Sail.end && left == nil && !still && splash.still == nil ? Sail.rock(t - Sail.end, l) : (y: 0, degrees: 0)
        for b in p.boats where b.opacity > 0 {
            var c = ctx
            c.opacity = ctx.opacity * b.opacity
            // The boat turns and grows around a point a little under its middle.
            c.translateBy(x: rest.minX + b.x + rest.width / 2, y: rest.minY + b.y + rock.y + rest.height * 0.6)
            c.rotate(by: .degrees(rock.degrees))
            c.scaleBy(x: b.scale, y: b.scale)
            c.draw(image("harbor-mark", b.tint), in: CGRect(x: -rest.width / 2, y: -rest.height * 0.6, width: rest.width, height: rest.height))
        }
    }
}

/// Asks for a name from anywhere in the app, also from a menu that closes at the same moment.
@MainActor @Observable
final class NameQuestion {
    static let shared = NameQuestion()
    fileprivate var title = ""
    fileprivate var text = ""
    fileprivate var isOpen = false
    /// A sheet asks in place of the screen under it.
    fileprivate var hosts: [UUID] = []
    @ObservationIgnored fileprivate var then: (String) -> Void = { _ in }
    func ask(_ title: String, _ text: String, then: @escaping (String) -> Void) {
        (self.title, self.text, self.then) = (title, text, then)
        isOpen = true
    }
}
private struct NameAlert: ViewModifier {
    @State private var q = NameQuestion.shared
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content
            .alert(q.title, isPresented: .init(get: { q.isOpen && q.hosts.last == id }, set: { if !$0 { q.isOpen = false } })) {
                TextField("Name", text: $q.text)
                Button("Save") { q.then(q.text) }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear { if !q.hosts.contains(id) { q.hosts.append(id) } }
            .onDisappear { q.hosts.removeAll { $0 == id } }
    }
}
extension View {
    func asksNames() -> some View { modifier(NameAlert()) }
}
