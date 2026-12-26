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
    static let muted = Color(red: 0.641, green: 0.645, blue: 0.652)
    static let accent = Color(red: 0.956, green: 0.636, blue: 0.359)
}

extension View {
    /// A list or form on Harbor's canvas instead of the system grey.
    func harborList() -> some View { scrollContentBackground(.hidden).background(Theme.canvas) }
}

/// Main action: dark text on the accent, readable at any size.
struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.black).lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Theme.accent.opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1), in: .rect(cornerRadius: 14))
    }
}

struct Chip: View {
    var title: String
    var on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 36)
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
