import SwiftUI

/// Colours and shapes of the chosen theme. A view that reads them is drawn again when the theme changes.
enum Theme {
    static var look: Look { LookStore.shared.look }
    /// True black lets an OLED screen switch those pixels off.
    @MainActor static var canvas: Color { look.id == Look.harbor.id && AppSettings.shared.trueBlack ? .black : look.canvas }
    static var surface: Color { look.surface }
    static var elevated: Color { look.elevated }
    static var ink: Color { look.ink }
    static var raised: Color { look.raised }
    static var subtle: Color { look.subtle }
    static var edge: Color { look.edge }
    static var muted: Color { look.muted }
    static var accent: Color { look.accent }
    /// Text on a button in the text colour.
    static var onInk: Color { look.isLight ? .white : .black }
    static var scheme: ColorScheme { look.isLight ? .light : .dark }
    static func radius(_ r: CGFloat) -> CGFloat { r * look.corners }
    static func title(_ s: Font.TextStyle) -> Font { .system(s, design: look.heading) }
}

extension View {
    /// A list or form on the theme's background instead of the system grey.
    func harborList() -> some View { font(.subheadline).scrollContentBackground(.hidden).backdrop() }
    func backdrop() -> some View { background { Backdrop().ignoresSafeArea() } }

    /// A banner that takes a share of the visible height, so it suits a small iPhone, an iPad and both orientations.
    func bannerHeight(_ share: CGFloat) -> some View {
        containerRelativeFrame(.vertical) { height, _ in min(max(height * share, 200), 560) }
    }
    /// Lets a picture end in whatever lies behind it.
    func fadesOut(from start: CGFloat = 0.45) -> some View {
        mask { LinearGradient(stops: [.init(color: .black, location: start), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
    }
    /// The frame of a poster or another picture in a row.
    func pictureFrame(_ corner: CGFloat = 10) -> some View { modifier(PictureFrame(corner: corner)) }
}

/// Heading or explanation of a part of a list.
struct SectionNote<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { Group { content }.foregroundStyle(Theme.muted) }
}

private struct PictureFrame: ViewModifier {
    var corner: CGFloat
    func body(content: Content) -> some View {
        let l = Theme.look, shape = RoundedRectangle(cornerRadius: Theme.radius(corner))
        content.background(Theme.surface).clipShape(shape)
            .overlay { if l.outlined { shape.stroke(l.edge) } }
            .shadow(color: .black.opacity(l.shadows ? 0.14 : 0), radius: l.shadows ? 7 : 0, y: l.shadows ? 4 : 0)
    }
}

/// Sizes that differ between a phone and the wide layout of an iPad.
enum Sizes {
    static func poster(_ c: UserInterfaceSizeClass?) -> CGFloat { c == .regular ? 150 : 108 }
    static func posterRow(_ c: UserInterfaceSizeClass?) -> CGFloat { poster(c) * 1.5 + 25 }
    /// Points of the longer side a full-width picture is decoded for.
    static func banner(_ c: UserInterfaceSizeClass?) -> CGFloat { c == .regular ? 1000 : 430 }
}

/// Main action, readable at any size.
struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.look.inkButton ? Theme.onInk : Theme.look.onAccent).lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background((Theme.look.inkButton ? Theme.ink : Theme.accent).opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1), in: .rect(cornerRadius: min(23, Theme.look.button)))
    }
}

struct Chip: View {
    var title: String
    var on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 32)
                .foregroundStyle(on ? (Theme.look.inkButton ? Theme.onInk : Theme.look.onAccent) : Theme.ink)
                .background(on ? (Theme.look.inkButton ? Theme.ink : Theme.accent) : Theme.elevated, in: .rect(cornerRadius: min(16, Theme.look.chip)))
                .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Message: View {
    var title: String
    var icon: String
    var text: String
    var body: some View {
        ContentUnavailableView { Label(title, systemImage: icon) } description: { Text(text) }
    }
}

struct ProgressLine: View {
    var value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.25))
                Capsule().fill(Theme.accent).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
