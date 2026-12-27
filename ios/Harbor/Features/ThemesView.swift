import SwiftUI

struct ThemesView: View {
    @State private var store = LookStore.shared
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 190 : 150), spacing: 16, alignment: .top)], spacing: 22) {
                ForEach(Look.all) { l in
                    let on = store.look.id == l.id
                    Button { withAnimation(.easeInOut(duration: 0.25)) { store.look = l } } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            LookPreview(look: l).clipShape(.rect(cornerRadius: 18))
                                .overlay { RoundedRectangle(cornerRadius: 18).stroke(on ? Theme.accent : Theme.edge, lineWidth: on ? 3 : 1) }
                            HStack(spacing: 6) {
                                Text(l.name).font(.subheadline.weight(.semibold))
                                if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                            }
                            Text(l.blurb).font(.caption).foregroundStyle(Theme.muted).lineLimit(3)
                        }
                        .multilineTextAlignment(.leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding()
        }
        .background { Backdrop().ignoresSafeArea() }
        .navigationTitle("Themes").navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: store.look.id)
    }
}

/// A small drawing of the home screen in a theme.
private struct LookPreview: View {
    var look: Look
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            hero.padding(.horizontal, look.cardHero ? 9 : 0).padding(.top, look.cardHero ? 9 : 0)
            title.padding(.horizontal, 9)
            HStack(spacing: 6) {
                ForEach([0.75, 0.45, 0.25], id: \.self) { o in
                    RoundedRectangle(cornerRadius: 6 * look.corners).fill(LinearGradient(colors: [look.accent.opacity(o), look.raised], startPoint: .top, endPoint: .bottom))
                        .overlay { if look.outlined { RoundedRectangle(cornerRadius: 6 * look.corners).stroke(look.edge) } }
                        .aspectRatio(2 / 3, contentMode: .fit)
                }
            }
            .padding(.horizontal, 9)
            Spacer(minLength: 0)
            menu
        }
        .frame(maxWidth: .infinity).aspectRatio(0.62, contentMode: .fit)
        .background { Backdrop(look: look) }
        .accessibilityHidden(true)
    }
    private var hero: some View {
        LinearGradient(colors: [look.accent.opacity(0.75), look.raised, look.canvas], startPoint: .topTrailing, endPoint: .bottomLeading)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(look.ink).frame(width: 58, height: 7)
                    RoundedRectangle(cornerRadius: 2).fill(look.muted).frame(width: 38, height: 4)
                    RoundedRectangle(cornerRadius: min(look.button, 7)).fill(look.inkButton ? look.ink : look.accent).frame(width: 34, height: 13)
                }
                .padding(9)
            }
            .frame(height: 88).clipShape(.rect(cornerRadius: look.cardHero ? 11 * look.corners : 0))
    }
    @ViewBuilder private var title: some View {
        let line = RoundedRectangle(cornerRadius: 2).fill(look.ink).frame(width: 48, height: 6)
        switch look.titles {
        case .marked: HStack(spacing: 4) { Rectangle().fill(look.accent).frame(width: 3, height: 10); line }
        case .tag: line.padding(.horizontal, 6).padding(.vertical, 4).overlay { Capsule().stroke(look.accent) }
        case .caps: HStack(spacing: 3) { ForEach(0..<6, id: \.self) { _ in Rectangle().fill(look.ink).frame(width: 5, height: 5) } }
        default: line
        }
    }
    @ViewBuilder private var menu: some View {
        switch look.menu {
        case .dock:
            HStack(spacing: 4) { ForEach(0..<6, id: \.self) { i in RoundedRectangle(cornerRadius: 5).fill(i == 0 ? look.accent : look.raised).frame(width: 14, height: 14) } }
                .padding(5).background(look.surface, in: .rect(cornerRadius: 9)).overlay { RoundedRectangle(cornerRadius: 9).stroke(look.edge) }
                .frame(maxWidth: .infinity).padding(.bottom, 9)
        case .pill, .system:
            HStack(spacing: 8) { ForEach(0..<5, id: \.self) { i in Capsule().fill(i == 0 ? look.accent : look.subtle).frame(width: i == 0 && look.menu == .pill ? 28 : 8, height: look.menu == .pill && i == 0 ? 14 : 8) } }
                .padding(.horizontal, 8).padding(.vertical, 5).background(look.surface, in: .capsule).overlay { Capsule().stroke(look.edge) }
                .frame(maxWidth: .infinity).padding(.bottom, 9)
        case .bar, .icons:
            HStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { i in
                    VStack(spacing: 6) {
                        Rectangle().fill(i == 0 && look.menu == .bar ? look.accent : .clear).frame(height: 2)
                        RoundedRectangle(cornerRadius: 3).fill(i == 0 ? look.accent : look.subtle).frame(width: look.menu == .bar ? 16 : 10, height: look.menu == .bar ? 6 : 10)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 9).background(look.surface).overlay(alignment: .top) { look.edge.frame(height: 1) }
        }
    }
}
