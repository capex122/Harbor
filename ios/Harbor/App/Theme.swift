import SwiftUI

/// Harbor's desktop colours (src/index.css), converted from oklch.
enum Theme {
    /// True black lets an OLED screen switch those pixels off.
    @MainActor static var canvas: Color {
        AppSettings.shared.trueBlack ? .black : Color(red: 0.065, green: 0.069, blue: 0.076)
    }
    static let surface = Color(red: 0.1, green: 0.104, blue: 0.112)
    static let elevated = Color(red: 0.146, green: 0.151, blue: 0.158)
    static let ink = Color(red: 0.956, green: 0.961, blue: 0.969)
    static let raised = Color(red: 0.192, green: 0.198, blue: 0.205)
    static let subtle = Color(red: 0.553, green: 0.557, blue: 0.564)
    static let edge = Color.white.opacity(0.09)
    static let muted = Color(red: 0.641, green: 0.645, blue: 0.652)
    static let accent = Color(red: 0.956, green: 0.636, blue: 0.359)
}

extension View {
    /// A list or form on Harbor's canvas instead of the system grey.
    func harborList() -> some View { font(.subheadline).scrollContentBackground(.hidden).background(Theme.canvas) }

    /// A banner that takes a share of the visible height, so it suits a small iPhone, an iPad and both orientations.
    func bannerHeight(_ share: CGFloat) -> some View {
        containerRelativeFrame(.vertical) { height, _ in min(max(height * share, 200), 560) }
    }
}

/// Sizes that differ between a phone and the wide layout of an iPad.
enum Sizes {
    static func poster(_ c: UserInterfaceSizeClass?) -> CGFloat { c == .regular ? 150 : 108 }
    static func posterRow(_ c: UserInterfaceSizeClass?) -> CGFloat { poster(c) * 1.5 + 25 }
    /// Points of the longer side a full-width picture is decoded for.
    static func banner(_ c: UserInterfaceSizeClass?) -> CGFloat { c == .regular ? 1000 : 430 }
}

/// Main action: dark text on the accent, readable at any size.
struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).foregroundStyle(.black).lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Theme.accent.opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1), in: .rect(cornerRadius: 14))
    }
}

struct Chip: View {
    var title: String
    var on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 32)
                .foregroundStyle(on ? Color.black : Theme.ink)
                .background(on ? Theme.ink : Theme.elevated, in: .capsule)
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
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(Theme.accent).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
