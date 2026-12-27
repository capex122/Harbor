import SwiftUI

// Parts that the manga and eBook screens share, laid out after the desktop's (src/views/manga.tsx, src/views/ebook.tsx).

/// What a card, the banner or a detail page shows of a title.
struct ReadingTitle: Identifiable, Hashable {
    var id: String
    var title: String
    var author: String?
    var text: String?
    var cover: URL?
    var headers: [String: String] = [:]
    var facts: [String] = []
}

/// A list that grows while it is scrolled.
@MainActor @Observable
final class Feed<Item: Identifiable & Sendable> where Item.ID: Sendable {
    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var error: String?
    /// True once the first answer is in.
    private(set) var isReady = false
    @ObservationIgnored private var page = 0
    private(set) var more = true
    @ObservationIgnored private var key = ""
    @ObservationIgnored private var get: (@Sendable (Int) async throws -> (items: [Item], more: Bool))?

    func start(_ k: String, _ g: @escaping @Sendable (Int) async throws -> (items: [Item], more: Bool)) async {
        guard k != key || (items.isEmpty && !isLoading) else { return }
        key = k
        get = g
        items = []
        page = 0
        more = true
        isReady = false
        isLoading = false
        await load()
    }
    func load() async {
        guard !isLoading, more, let get else { return }
        isLoading = true
        error = nil
        let k = key
        do {
            let r = try await get(page + 1)
            guard k == key else { return }
            page += 1
            let known = Set(items.map(\.id))
            let new = r.items.filter { !known.contains($0.id) }
            items += new
            // Some sources answer every page with the first one.
            more = r.more && !new.isEmpty
        } catch {
            guard k == key else { return }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { key = "" } else { self.error = error.localizedDescription }
        }
        isLoading = false
        isReady = true
    }
}

// MARK: Banner

struct ReadingHero: View {
    enum Style { case manga, book }
    var items: [ReadingTitle]
    var style: Style
    var isFavorite: (ReadingTitle) -> Bool
    var favorite: (ReadingTitle) -> Void
    var open: (ReadingTitle) -> Void
    @State private var index = 0
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var scene
    private var isWide: Bool { sizeClass == .regular }

    var body: some View {
        let height: CGFloat = isWide ? 440 : 330
        ZStack(alignment: .bottomLeading) {
            Color.clear.overlay(alignment: .trailing) {
                Image(style == .manga ? "manga-hero" : "ebook-hero").resizable().aspectRatio(contentMode: .fill)
                    .saturation(style == .book ? 0.5 : 1).brightness(style == .book ? -0.2 : 0)
                    .frame(width: isWide ? nil : height * 1.5, height: height, alignment: .trailing)
            }
            .clipped()
            .opacity(isWide ? 0.75 : 0.55)
            .mask { LinearGradient(stops: [.init(color: .clear, location: 0.05), .init(color: .black.opacity(0.45), location: 0.55), .init(color: .black, location: 1)], startPoint: .leading, endPoint: .trailing) }
            .fadesOut(from: 0.4)
            if items.isEmpty { placeholder } else { page }
        }
        .frame(height: height)
        .task(id: "\(index)|\(items.count)|\(scene == .active)") {
            // The banner moves on by itself, but never at the cost of a phone that is saving power.
            guard items.count > 1, scene == .active, !still, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            try? await Task.sleep(for: .seconds(9))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.4)) { index = (index + 1) % items.count } }
        }
        .onChange(of: items.count) { index = 0 }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 10) {
            let t = items[min(index, items.count - 1)]
            HStack(alignment: .bottom, spacing: 20) {
                copy(t)
                Spacer(minLength: 0)
                Button { open(t) } label: {
                    BookCover(url: t.cover, headers: t.headers, width: isWide ? 200 : 104, isBook: style == .book)
                }
                .buttonStyle(.plain).accessibilityLabel(t.title)
            }
            .id(t.id)
            .transition(.opacity)
            if items.count > 1 {
                HStack(spacing: 6) {
                    ForEach(items.indices, id: \.self) { i in
                        Button { withAnimation(.easeInOut(duration: 0.3)) { index = i } } label: {
                            Capsule().fill(i == index ? Theme.accent : Theme.subtle.opacity(0.6)).frame(width: i == index ? 26 : 8, height: 6)
                                .frame(height: 28).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Slide \(i + 1)").accessibilityAddTraits(i == index ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.horizontal, isWide ? 40 : 16).padding(.bottom, 6)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 30).onEnded { g in
            guard abs(g.translation.width) > abs(g.translation.height), items.count > 1 else { return }
            withAnimation(.easeInOut(duration: 0.3)) { index = (index + (g.translation.width < 0 ? 1 : items.count - 1)) % items.count }
        })
    }
    private func copy(_ t: ReadingTitle) -> some View {
        VStack(alignment: .leading, spacing: isWide ? 12 : 8) {
            Label(style == .manga ? "Featured manga" : "Featured book", systemImage: "book").font(.caption.weight(.semibold)).textCase(.uppercase).kerning(1.6)
                .foregroundStyle(Theme.accent)
            Text(t.title).font(.system(isWide ? .largeTitle : .title2, design: Theme.look.heading).weight(.medium)).lineLimit(3).minimumScaleFactor(0.8)
            if let a = t.author, !a.isEmpty { Text(a).font(.subheadline.weight(.medium)).foregroundStyle(Theme.muted).lineLimit(1) }
            if !t.facts.isEmpty { Text(t.facts.joined(separator: "  ·  ")).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
            if let s = t.text, !s.isEmpty { Text(s).font(.footnote).foregroundStyle(Theme.muted).lineLimit(isWide ? 3 : 2) }
            HStack(spacing: 10) {
                Button { open(t) } label: { Label("Read now", systemImage: "book") }.buttonStyle(PillButton(kind: .main))
                Button { favorite(t) } label: { Image(systemName: isFavorite(t) ? "heart.fill" : "heart").foregroundStyle(isFavorite(t) ? Theme.accent : Theme.ink) }
                    .buttonStyle(PillButton(kind: .round)).accessibilityLabel(isFavorite(t) ? "Remove from favorites" : "Add to favorites")
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: 540, alignment: .leading)
    }
    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach([0.3, 0.7, 0.5], id: \.self) { w in RoundedRectangle(cornerRadius: Theme.radius(6)).fill(Theme.elevated).frame(width: 260 * w, height: w > 0.6 ? 28 : 14) }
        }
        .padding(isWide ? 40 : 16)
        .accessibilityLabel("Loading")
    }
}

// MARK: Covers and rows

/// A cover; books get the spine and page edges they have on the desktop.
struct BookCover: View {
    var url: URL?
    var headers: [String: String] = [:]
    var width: CGFloat
    var isBook = true
    var body: some View {
        RemoteImage(url: url, side: width * 1.5, headers: headers, placeholder: "book.closed").frame(width: width, height: width * 1.5)
            .background(Theme.elevated)
            .overlay(alignment: .leading) {
                if isBook {
                    LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0), .init(color: .white.opacity(0.16), location: 0.35), .init(color: .black.opacity(0.28), location: 0.6), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing).frame(width: max(7, width * 0.08))
                }
            }
            .clipShape(shape)
            .background(alignment: .trailing) {
                if isBook { shape.fill(Color(red: 0.87, green: 0.84, blue: 0.77)).offset(x: 3, y: 2) }
            }
            .overlay { shape.stroke(Theme.edge) }
            .padding(.trailing, isBook ? 3 : 0)
    }
    private var shape: UnevenRoundedRectangle {
        let r = Theme.radius(12)
        return isBook ? .init(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: 7, topTrailingRadius: 7) : .init(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: r, topTrailingRadius: r)
    }
}

struct CoverCard: View {
    var item: ReadingTitle
    var width: CGFloat
    var isBook: Bool
    /// Chapter and whole book, 0 to 1.
    var progress: (chapter: Double, whole: Double, label: String)?
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            BookCover(url: item.cover, headers: item.headers, width: isBook ? width - 3 : width, isBook: isBook)
            Text(item.title).font(.footnote.weight(.medium)).lineLimit(2, reservesSpace: true)
            if let a = item.author, !a.isEmpty { Text(a).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
            if let progress {
                Text(progress.label).font(.caption2).foregroundStyle(Theme.accent).lineLimit(1)
                ProgressLine(value: progress.whole)
            } else if !item.facts.isEmpty { Text(item.facts.joined(separator: " · ")).font(.caption2).foregroundStyle(Theme.subtle).lineLimit(1) }
        }
        .multilineTextAlignment(.leading)
        .frame(width: width, alignment: .topLeading)
        .contentShape(.rect)
    }
}

struct RailTitle: View {
    var title: String
    var subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if Theme.look.titles == .plain { Text(title).font(.title3.weight(.medium)) } else { RowTitle(title) }
            if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(Theme.muted) }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

struct Rail<Item: Identifiable, Card: View>: View {
    var title: String
    var subtitle: String?
    var items: [Item]
    @ViewBuilder var card: (Item) -> Card
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RailTitle(title: title, subtitle: subtitle).padding(.horizontal)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { ForEach(items, content: card) }.padding(.horizontal)
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// Large entry with fanned covers, as under the desktop's banner.
struct EntryCard: View {
    var title: String
    var subtitle: String
    var covers: [URL]
    var headers: [String: String] = [:]
    var icon = "books.vertical"
    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if covers.isEmpty { Image(systemName: icon).font(.title3).foregroundStyle(Theme.subtle).frame(width: 46, height: 46).background(Theme.elevated, in: .rect(cornerRadius: Theme.radius(12))) }
                else {
                    ForEach(Array(covers.prefix(3).enumerated().reversed()), id: \.offset) { i, u in
                        RemoteImage(url: u, side: 42, headers: headers, placeholder: "").frame(width: 28, height: 40).background(Theme.raised).clipShape(.rect(cornerRadius: Theme.radius(5)))
                            .rotationEffect(.degrees([0, -18, 18][i])).offset(x: [0, -11, 11][i])
                    }
                }
            }
            .frame(width: 60, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.subtle)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 78)
        .background(Theme.elevated.opacity(0.5), in: .rect(cornerRadius: Theme.radius(16)))
        .overlay { RoundedRectangle(cornerRadius: Theme.radius(16)).stroke(Theme.edge) }
        .contentShape(.rect)
    }
}

/// Reading progress with its cover, wide enough for the chapter's name.
struct ContinueCard: View {
    var item: ReadingTitle
    var label: String
    var value: Double
    var body: some View {
        HStack(spacing: 14) {
            BookCover(url: item.cover, headers: item.headers, width: 62, isBook: false)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(label).font(.caption).foregroundStyle(value >= 1 ? Theme.accent : Theme.muted).lineLimit(1)
                HStack(spacing: 8) {
                    ProgressLine(value: value)
                    Text(value, format: .percent.precision(.fractionLength(0))).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.subtle)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(12).frame(width: 300, alignment: .leading)
        .background(Theme.elevated.opacity(0.5), in: .rect(cornerRadius: Theme.radius(16)))
        .overlay { RoundedRectangle(cornerRadius: Theme.radius(16)).stroke(Theme.edge) }
        .contentShape(.rect)
    }
}

/// Covers in as many columns as fit.
struct CoverGrid<Item: Identifiable, Content: View>: View {
    var items: [Item]
    var end: () -> Void = {}
    @ViewBuilder var card: (Item, CGFloat) -> Content
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        let width = Sizes.poster(sizeClass)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width + 40), spacing: 12, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(items) { i in card(i, width).onAppear { if i.id == items.last?.id { end() } } }
        }
        .padding(.horizontal)
    }
}

// MARK: Controls

struct PillButton: ButtonStyle {
    enum Kind { case main, plain, round }
    var kind = Kind.plain
    /// On the desktop these buttons are white in Harbor's own look.
    private var isHarbor: Bool { Theme.look.id == Look.harbor.id }
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).lineLimit(1)
            .foregroundStyle(kind == .main ? (Theme.look.inkButton || isHarbor ? Theme.onInk : Theme.look.onAccent) : Theme.ink)
            .padding(.horizontal, kind == .round ? 0 : 20).frame(minWidth: 44, minHeight: 44)
            .background(kind == .main ? (Theme.look.inkButton || isHarbor ? Theme.ink : Theme.accent) : Theme.ink.opacity(0.09), in: .rect(cornerRadius: min(22, isHarbor ? 22 : Theme.look.button)))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

struct FactPill: View {
    var text: String
    var dot = false
    var isAccent = false
    var body: some View {
        HStack(spacing: 6) {
            if dot { Circle().fill(.green).frame(width: 7, height: 7) }
            Text(text).lineLimit(1)
        }
        .font(.caption).foregroundStyle(isAccent ? Theme.accent : Theme.muted)
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(isAccent ? Theme.accent.opacity(0.15) : Theme.elevated.opacity(0.7), in: .capsule)
        .overlay { Capsule().stroke(Theme.edge) }
    }
}

/// Places its children one after another and starts a new line when one does not fit.
struct Wrap: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, proposal.width ?? .infinity).size }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, b.width).points) {
            v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .init(width: b.width, height: nil))
        }
    }
    private func place(_ views: Subviews, _ width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in views {
            var s = v.sizeThatFits(.unspecified)
            if s.width > width { s = v.sizeThatFits(.init(width: width, height: nil)) }
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}

/// A menu that shows its choice, for source, status, genre and order.
struct ChoiceMenu<Value: Hashable>: View {
    var title: String
    var options: [(value: Value, label: String)]
    @Binding var value: Value
    var body: some View {
        Menu {
            Picker(title, selection: $value) { ForEach(options, id: \.value) { Text($0.label).tag($0.value) } }
        } label: {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(Theme.subtle)
                Text(options.first { $0.value == value }?.label ?? "").foregroundStyle(Theme.ink)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Theme.subtle)
            }
            .font(.footnote.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 14).frame(minHeight: 38)
            .background(Theme.elevated.opacity(0.7), in: .capsule).overlay { Capsule().stroke(Theme.edge) }
            .frame(minHeight: 44).contentShape(.rect)
        }
    }
}

struct SearchLine: View {
    var prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.subtle)
            TextField(prompt, text: $text).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
            if !text.isEmpty { Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).foregroundStyle(Theme.subtle) }
        }
        .font(.subheadline).padding(.horizontal, 14).frame(minHeight: 44)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.radius(10))).overlay { RoundedRectangle(cornerRadius: Theme.radius(10)).stroke(Theme.edge) }
    }
}

struct EmptyNote: View {
    var text: String
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.vertical, 40).padding(.horizontal, 20)
            .background(Theme.surface.opacity(0.5), in: .rect(cornerRadius: Theme.radius(16))).overlay { RoundedRectangle(cornerRadius: Theme.radius(16)).stroke(Theme.edge) }
    }
}

// MARK: Detail page

/// Blurred cover behind the facts of a title, with the page's buttons below them.
struct DetailHeader<Actions: View>: View {
    var item: ReadingTitle
    var altTitle: String?
    var isOngoing = false
    var status: String?
    var genres: [String]
    var isBook: Bool
    var empty: String
    @ViewBuilder var actions: Actions
    @State private var expanded = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let wide = sizeClass == .regular
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom, spacing: 18) {
                BookCover(url: item.cover, headers: item.headers, width: wide ? 200 : 120, isBook: isBook).shadow(color: .black.opacity(0.4), radius: 14, y: 8)
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title).font(.system(wide ? .largeTitle : .title2, design: Theme.look.heading).weight(.medium)).lineLimit(5).minimumScaleFactor(0.7)
                    if let altTitle, !altTitle.isEmpty, altTitle != item.title { Text(altTitle).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2) }
                    if let a = item.author, !a.isEmpty { Text("by \(a)").font(.footnote).foregroundStyle(Theme.muted).lineLimit(2) }
                    if wide { facts }
                }
            }
            if !wide { facts }
            actions
            VStack(alignment: .leading, spacing: 6) {
                let text = item.text ?? ""
                Text(text.isEmpty ? empty : text).font(.subheadline).foregroundStyle(Theme.muted).lineSpacing(3).lineLimit(expanded ? nil : 4)
                if text.count > 180 { Button(expanded ? "Show less" : "Show more") { expanded.toggle() }.font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).frame(minHeight: 32) }
            }
            .frame(maxWidth: 720, alignment: .leading)
        }
        .padding(.horizontal).padding(.top, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
            RemoteImage(url: item.cover, side: 160, headers: item.headers, placeholder: "").scaleEffect(1.2).blur(radius: 28).opacity(0.36)
                .frame(height: 420).clipped().fadesOut(from: 0)
                .padding(.top, -120)
        }
    }
    private var facts: some View {
        Wrap {
            if let status, !status.isEmpty { FactPill(text: status, dot: isOngoing) }
            ForEach(item.facts, id: \.self) { FactPill(text: $0) }
            ForEach(genres, id: \.self) { FactPill(text: $0) }
        }
    }
}

struct ChapterLine: Identifiable, Hashable {
    var id: String
    var number: String?
    var title: String
    var note: String?
    var volume: String?
    var isRead = false
    var isHere = false
}

/// Chapters as a list or a grid, with search, order and pages of thirty, as on the desktop.
struct ChapterSection: View {
    var chapters: [ChapterLine]
    /// The order the chapters are given in.
    var givenNewestFirst: Bool
    var open: (String) -> Void
    @State private var query = ""
    @State private var newest: Bool?
    @State private var shown = 30
    @State private var volume: String?
    @AppStorage("reading.chapters.grid") private var grid = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var volumes: [String] {
        var seen: [String] = []
        for c in chapters { if let v = c.volume, !v.isEmpty, !seen.contains(v) { seen.append(v) } }
        return seen
    }
    private var selected: [ChapterLine] {
        var list = chapters
        if let volume { list = list.filter { $0.volume == volume } }
        if (newest ?? givenNewestFirst) != givenNewestFirst { list.reverse() }
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? list : list.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.number == q }
    }

    var body: some View {
        let list = selected, volumes = volumes
        VStack(alignment: .leading, spacing: 14) {
            if volumes.count > 1 {
                HStack { Text("Volumes").font(.title3.weight(.medium)); Text("\(volumes.count)").foregroundStyle(Theme.subtle) }
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        Chip(title: "All", on: volume == nil) { volume = nil }
                        ForEach(volumes, id: \.self) { v in Chip(title: Double(v) == nil ? v : "Volume \(v)", on: volume == v) { volume = v; shown = 30 } }
                    }
                }
                .scrollIndicators(.hidden)
            }
            HStack(spacing: 10) {
                Text("Chapters").font(.title3.weight(.medium))
                Text("\(list.count)").foregroundStyle(Theme.subtle)
                Spacer()
                Button(grid ? "Show as a list" : "Show as a grid", systemImage: grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }
                    .labelStyle(.iconOnly).frame(width: 40, height: 44).foregroundStyle(Theme.ink)
                Picker("Order", selection: Binding { newest ?? givenNewestFirst } set: { newest = $0 }) { Text("Newest").tag(true); Text("Oldest").tag(false) }
                    .pickerStyle(.segmented).frame(width: 160)
            }
            if chapters.count > 8 { SearchLine(prompt: "Search chapters", text: $query) }
            if list.isEmpty { EmptyNote(text: "No chapters match your search.") }
            else if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 220 : 150), spacing: 10)], spacing: 10) {
                    ForEach(list.prefix(shown)) { c in
                        Button { open(c.id) } label: { row(c).frame(maxHeight: .infinity).background(Theme.elevated.opacity(0.7), in: .rect(cornerRadius: Theme.radius(10))) }.buttonStyle(.plain)
                    }
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(list.prefix(shown)) { c in
                        Button { open(c.id) } label: { row(c) }.buttonStyle(.plain)
                        Rectangle().fill(Theme.edge).frame(height: 1)
                    }
                }
                .background(Theme.surface.opacity(0.6)).clipShape(.rect(cornerRadius: Theme.radius(16))).overlay { RoundedRectangle(cornerRadius: Theme.radius(16)).stroke(Theme.edge) }
            }
            if list.count > shown {
                HStack {
                    Button("Show more chapters (\(list.count - shown) left)") { shown += 30 }.buttonStyle(PillButton())
                    Button("Show all") { shown = list.count }.font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal)
    }
    private func row(_ c: ChapterLine) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let n = c.number { Text("Ch. \(n)").font(.caption).foregroundStyle(c.isHere ? Theme.accent : Theme.subtle) }
                Text(c.title).font(.subheadline.weight(.semibold)).foregroundStyle(c.isRead ? Theme.muted : Theme.ink).lineLimit(2)
                if let n = c.note { Text(n).font(.caption).foregroundStyle(Theme.subtle).lineLimit(1) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if c.isHere { Image(systemName: "bookmark.fill").foregroundStyle(Theme.accent).accessibilityLabel("You are here") }
            else { Image(systemName: c.isRead ? "checkmark" : "book").foregroundStyle(Theme.subtle).accessibilityLabel(c.isRead ? "Read" : "Not read") }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(.rect)
    }
}

// MARK: Reader settings

struct SettingGroup<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption.weight(.semibold)).textCase(.uppercase).kerning(1.6).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// A choice shown as a card, with a drawing from the desktop or a symbol.
struct OptionCard: View {
    var title: String
    var icon: String?
    var symbol: String?
    var isTurned = false
    var isOn: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                if let icon { Image(icon).resizable().scaledToFit().frame(width: 44, height: 44).rotationEffect(.degrees(isTurned ? 90 : 0)) }
                else if let symbol { Image(systemName: symbol).font(.title2).frame(width: 44, height: 44) }
                Text(title).font(.caption.weight(.medium)).lineLimit(2).minimumScaleFactor(0.8)
            }
            .foregroundStyle(Theme.ink).multilineTextAlignment(.center)
            .padding(8).frame(maxWidth: .infinity, minHeight: 92)
            .background(isOn ? Theme.accent.opacity(0.12) : Theme.elevated.opacity(0.5), in: .rect(cornerRadius: Theme.radius(14)))
            .overlay { RoundedRectangle(cornerRadius: Theme.radius(14)).stroke(isOn ? Theme.accent : Theme.edge, lineWidth: isOn ? 1.5 : 1) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Small text choices side by side.
struct OptionRow<Value: Hashable>: View {
    var options: [(value: Value, label: String)]
    @Binding var value: Value
    var font: (Value) -> Font = { _ in .subheadline.weight(.medium) }
    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.value) { o in
                Button { value = o.value } label: {
                    Text(o.label).font(font(o.value)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(value == o.value ? Theme.accent : Theme.ink)
                        .overlay { RoundedRectangle(cornerRadius: Theme.radius(12)).stroke(value == o.value ? Theme.accent : Theme.edge, lineWidth: value == o.value ? 1.5 : 1) }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(value == o.value ? .isSelected : [])
            }
        }
    }
}

struct RangeRow: View {
    var title: String
    var symbol: String?
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 1
    var show: (Double) -> String = { $0.formatted(.number.precision(.fractionLength(0))) }
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                if let symbol { Image(systemName: symbol).frame(width: 22).foregroundStyle(Theme.muted) }
                Text(title)
                Spacer()
                Text(show(value)).monospacedDigit().foregroundStyle(Theme.muted)
            }
            .font(.subheadline).accessibilityHidden(true)
            Slider(value: $value, in: range, step: step) { Text(title) }.accessibilityValue(show(value))
        }
    }
}

struct SwitchRow: View {
    var title: String
    var note: String?
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.medium))
                if let note { Text(note).font(.caption).foregroundStyle(Theme.muted) }
            }
        }
        .tint(Theme.accent).frame(minHeight: 44)
    }
}

extension Color {
    /// "#rrggbb"
    init(hex: String) {
        let n = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)
    }
    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func part(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", part(r), part(g), part(b))
    }
}

// MARK: Collections

/// The title lists behind the desktop's Collections screens (engine/collections.mjs).
struct ReadingCollection: Decodable, Identifiable, Hashable {
    var id: String; var name: String; var subtitle: String; var award: Bool; var titles: [String]
    private struct All: Decodable { var manga: [ReadingCollection]; var ebook: [ReadingCollection] }
    private static let all: All? = Bundle.main.url(forResource: "collections", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(All.self, from: $0) }
    static var manga: [ReadingCollection] { all?.manga ?? [] }
    static var ebook: [ReadingCollection] { all?.ebook ?? [] }

    static func plain(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty && $0 != "the" }.joined(separator: " ")
    }
    /// The best of a source's answers, if one really is this title.
    static func match<T>(_ title: String, in found: [T], name: (T) -> String) -> T? {
        let want = plain(title)
        return found.first { plain(name($0)) == want } ?? found.first { let n = plain(name($0)); return !n.isEmpty && (n.hasPrefix(want + " ") || want.hasPrefix(n + " ")) }
    }
}

/// Lists of titles. A cover is looked up in the user's source only when its card comes into view.
struct CollectionsView<Item: Identifiable & Sendable>: View {
    var collections: [ReadingCollection]
    var isBook: Bool
    var find: (String) async -> Item?
    var title: (Item) -> ReadingTitle
    var open: (Item) -> Void
    var search: (String) -> Void
    @State private var found: [String: Item] = [:]
    @State private var asked: Set<String> = []
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                ForEach(collections) { c in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            if c.award { Image(systemName: "trophy.fill").foregroundStyle(Theme.accent).padding(.top, 3) }
                            RailTitle(title: c.name, subtitle: c.subtitle)
                        }
                        .padding(.horizontal)
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 14) { ForEach(c.titles, id: \.self, content: card) }.padding(.horizontal)
                        }
                        .scrollIndicators(.hidden)
                    }
                }
            }
            .padding(.vertical)
        }
        .backdrop()
        .navigationTitle("Collections").navigationBarTitleDisplayMode(.inline)
    }
    private func card(_ name: String) -> some View {
        Button { if let i = found[name] { open(i) } else { search(name) } } label: {
            CoverCard(item: found[name].map(title) ?? ReadingTitle(id: name, title: name), width: Sizes.poster(sizeClass), isBook: isBook)
        }
        .buttonStyle(.plain)
        .task {
            guard asked.insert(name).inserted else { return }
            let i = await find(name)
            if Task.isCancelled, i == nil { asked.remove(name) } else { found[name] = i }
        }
    }
}
