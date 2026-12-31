import SwiftUI

struct ComicPage: Identifiable, Sendable {
    enum Source: Sendable { case remote(URL, [String: String]), zip(ZipArchive, ZipArchive.Entry) }
    var id: Int
    var source: Source
    func image(crop: Bool, invert: Bool) async -> UIImage? {
        let found: UIImage?
        switch source {
        case .remote(let u, let h): found = await ImageStore.shared.image(u, maxPixel: 2400, headers: h)
        case .zip(let z, let e): found = await Task.detached { (try? z.read(e)).flatMap { ImageStore.decode($0, maxPixel: 2400) } }.value
        }
        guard let found, crop || invert else { return found }
        return await Task.detached {
            var i = found
            if crop, let c = PageArt.trimmed(i) { i = c }
            return invert ? PageArt.inverted(i) : i
        }.value
    }
}

enum PageArt {
    /// The part of a page inside its even border, or nil when there is none worth cutting.
    static func content(gray: [UInt8], width: Int, height: Int) -> CGRect? {
        guard width > 8, height > 8, gray.count >= width * height else { return nil }
        let paper = Int(gray[0])
        // A border has one tone in all four corners.
        for c in [width - 1, (height - 1) * width, height * width - 1] where abs(Int(gray[c]) - paper) > 14 { return nil }
        func plain(_ cells: StrideTo<Int>) -> Bool {
            var off = 0, n = 0
            for c in cells { n += 1; if abs(Int(gray[c]) - paper) > 22 { off += 1 } }
            return off * 200 <= n
        }
        func row(_ y: Int) -> Bool { plain(stride(from: y * width, to: (y + 1) * width, by: 1)) }
        func column(_ x: Int) -> Bool { plain(stride(from: x, to: height * width, by: width)) }
        var top = 0, bottom = height, left = 0, right = width
        while top < bottom, row(top) { top += 1 }
        while bottom > top, row(bottom - 1) { bottom -= 1 }
        while left < right, column(left) { left += 1 }
        while right > left, column(right - 1) { right -= 1 }
        // An almost empty page stays as it is.
        guard right - left > width / 3, bottom - top > height / 3, right - left < width || bottom - top < height else { return nil }
        return CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height), width: Double(right - left) / Double(width), height: Double(bottom - top) / Double(height))
    }
    static func trimmed(_ i: UIImage) -> UIImage? {
        guard let cg = i.cgImage, cg.width > 0 else { return nil }
        let w = min(300, cg.width), h = max(1, cg.height * w / cg.width)
        var gray = [UInt8](repeating: 255, count: w * h)
        let drawn = gray.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn, let r = content(gray: gray, width: w, height: h) else { return nil }
        let W = Double(cg.width), H = Double(cg.height)
        return cg.cropping(to: CGRect(x: r.minX * W, y: r.minY * H, width: r.width * W, height: r.height * H).integral).map { UIImage(cgImage: $0, scale: i.scale, orientation: .up) }
    }
    static func inverted(_ i: UIImage) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = i.scale
        f.opaque = true
        let r = CGRect(origin: .zero, size: i.size)
        return UIGraphicsImageRenderer(size: i.size, format: f).image { c in
            i.draw(in: r)
            // The difference to white is the negative.
            UIColor.white.setFill()
            c.fill(r, blendMode: .difference)
        }
    }
    /// Pages that are shown together. A wide page is a spread by itself, and so is the first one where asked.
    static func spreads(_ count: Int, wide: Set<Int>, cover: Bool) -> [[Int]] {
        var out: [[Int]] = [], i = 0
        while i < count {
            if (cover && i == 0) || wide.contains(i) || i + 1 >= count || wide.contains(i + 1) { out.append([i]); i += 1 } else { out.append([i, i + 1]); i += 2 }
        }
        return out
    }
}

/// Reads a list of chapters, with the modes and settings of the desktop's manga reader.
struct MangaReader: View {
    struct Chapter: Identifiable, Hashable { var id: String; var title: String }
    /// Bookmarks of the open title.
    struct Marks {
        var list: @MainActor () -> [MangaMark]
        /// Chapter, page and how many pages it has.
        var add: @MainActor (Int, Int, Int) -> Void
    }
    enum Panel: String, Identifiable { case chapters, settings, night, marks; var id: String { rawValue } }
    var title: String
    /// In reading order.
    var chapters: [Chapter]
    @State var index: Int
    @State var start: Int
    @State var isPrivate = false
    var load: (Int) async throws -> [ComicPage]
    /// Chapter, page and how many pages it has.
    var turned: (Int, Int, Int) -> Void
    var marks: Marks?
    @State var panel: Panel?
    @State private var prefs = ReaderPrefs.shared
    @State private var pages: [ComicPage] = []
    @State private var error: String?
    @State private var page: Int?
    @State private var ratios: [Int: CGFloat] = [:]
    @State private var bars = true
    @State private var now = Date()
    @State private var drag: Double?
    @Environment(\.dismiss) private var dismiss

    private var manga: MangaPrefs { prefs.manga }
    private var isNight: Bool { prefs.night.isActive(at: now) }
    private var isInverted: Bool { isNight && prefs.night.inverted }
    private var current: Int { min(page ?? 0, max(0, pages.count - 1)) }
    private var hidesTracks: Bool { isPrivate || manga.privateReading }
    private var spreads: [[Int]] {
        guard manga.mode.isSpread else { return pages.indices.map { [$0] } }
        return PageArt.spreads(pages.count, wide: manga.smartSpreads ? Set(ratios.filter { $0.value > 1.1 }.keys) : [], cover: manga.singleCover || manga.mode == .book)
    }

    var body: some View {
        ZStack {
            Color(hex: manga.bg.hex)
            if let error { VStack(spacing: 14) { Text(error); Button("Try again") { Task { await open() } }.buttonStyle(PillButton()) }.padding(30) }
            else if pages.isEmpty { ProgressView() }
            else {
                Group { if manga.mode.isStrip { strip } else { paged } }
                    .environment(\.layoutDirection, manga.rtl && manga.mode != .long ? .rightToLeft : .leftToRight)
                    .id("\(manga.mode.rawValue)\(index)")
                if isNight {
                    Color(red: 1, green: 0.55, blue: 0.1).opacity(prefs.night.warmth / 100 * 0.35).allowsHitTesting(false)
                    Color.black.opacity(1 - prefs.night.brightness / 100).allowsHitTesting(false)
                }
            }
        }
        .foregroundStyle(manga.bg == .light ? Color.black : .white)
        .contentShape(.rect)
        .ignoresSafeArea()
        .overlay(alignment: .top) { if bars || pages.isEmpty { top.transition(.opacity) } }
        .overlay(alignment: .bottom) { if bars, !pages.isEmpty { bottom.transition(.opacity) } }
        .overlay { if bars, !pages.isEmpty, !manga.focusMode { arrows } }
        .statusBarHidden(!bars)
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(bars ? .automatic : .hidden)
        .sheet(item: $panel) { p in
            Group {
                switch p {
                case .chapters: MangaChapterPanel(chapters: chapters, current: index) { go($0); panel = nil }
                case .settings: MangaSettings()
                case .marks:
                    MangaMarkPanel(marks: marks?.list() ?? []) { m in
                        panel = nil
                        if let i = chapters.firstIndex(where: { $0.id == m.chapterId }) { go(i, page: m.page - 1) }
                    } known: { m in chapters.contains { $0.id == m.chapterId } }
                case .night: ReaderPanel(title: "Night reading") { NightSettings() }
                }
            }
            .asksNames()
            .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium)).presentationBackground(Theme.surface).environment(\.colorScheme, Theme.scheme).fontDesign(Theme.look.text)
        }
        .task { if pages.isEmpty { await open() } }
        .task(id: prefs.night.mode) {
            now = Date()
            while prefs.night.mode == .scheduled, !Task.isCancelled { try? await Task.sleep(for: .seconds(60)); now = Date() }
        }
        .onChange(of: page) { _, p in
            guard let p, !pages.isEmpty else { return }
            let last = manga.mode.isSpread ? spreads.first { $0.contains(p) }?.last ?? p : p
            if !hidesTracks { turned(index, min(last, pages.count - 1), pages.count) }
            if manga.focusMode, bars, drag == nil { withAnimation { bars = false } }
        }
        .task(id: page) {
            // The card after the last page: stay on it for a moment and the next chapter opens.
            guard page == pages.count, !pages.isEmpty, manga.autoNextChapter, index + 1 < chapters.count else { return }
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { go(index + 1) }
        }
    }

    // MARK: Pages

    private var strip: some View {
        GeometryReader { g in
            let long = manga.mode == .long
            let across = (long ? min(g.size.width, g.size.width > 700 ? 820 : .infinity) : g.size.height) * manga.zoom
            ScrollView(manga.zoom > 1 ? [.vertical, .horizontal] : long ? .vertical : .horizontal) {
                Group {
                    if long {
                        LazyVStack(spacing: 0) { stripPages(across, long, g.size) }.scrollTargetLayout().frame(width: max(across, g.size.width))
                    } else {
                        LazyHStack(spacing: 0) { stripPages(across, long, g.size) }.scrollTargetLayout().frame(height: max(across, g.size.height))
                    }
                }
                .onTapGesture { tap(nil) }
            }
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
        }
    }
    @ViewBuilder private func stripPages(_ across: CGFloat, _ long: Bool, _ size: CGSize) -> some View {
        ForEach(pages) { p in
            let ratio = ratios[p.id] ?? 0.7
            StripPage(page: p, crop: manga.cropBorders, invert: isInverted) { note(p.id, $0) }
                .frame(width: long ? across : across * ratio, height: long ? across / ratio : across)
                .id(p.id)
        }
        ending.frame(width: size.width, height: size.height).id(pages.count)
    }
    private var paged: some View {
        let list = spreads
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(list, id: \.first) { s in
                    SpreadPage(pages: s.compactMap { pages.indices.contains($0) ? pages[$0] : nil }, prefs: manga, invert: isInverted, seen: note, tapped: tap)
                        .containerRelativeFrame([.horizontal, .vertical]).id(s[0])
                }
                ending.containerRelativeFrame([.horizontal, .vertical]).contentShape(.rect).onTapGesture { tap(nil) }.id(pages.count)
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
    }
    private func note(_ i: Int, _ size: CGSize) {
        guard size.height > 0 else { return }
        let r = size.width / size.height
        if ratios[i] != r { ratios[i] = r }
    }
    private var ending: some View {
        VStack(spacing: 14) {
            if !manga.hideChapterEndHint {
                Text("Chapter finished").font(.caption.weight(.semibold)).textCase(.uppercase).kerning(1.6).foregroundStyle(Theme.accent)
                Text(chapters[index].title).font(.system(.title3, design: Theme.look.heading)).multilineTextAlignment(.center)
            }
            if index + 1 < chapters.count {
                if manga.autoNextChapter { ProgressView().padding(.top, 6) }
                Button("Next: \(chapters[index + 1].title)") { go(index + 1) }.buttonStyle(PillButton(kind: .main))
            } else {
                Text("This is the last chapter there is.").font(.subheadline).opacity(0.7)
                Button("Close") { dismiss() }.buttonStyle(PillButton(kind: .main))
            }
        }
        .padding(30).environment(\.layoutDirection, .leftToRight)
    }

    // MARK: Moving

    private func open() async {
        let i = index
        error = nil
        pages = []
        ratios = [:]
        page = nil
        do {
            let p = try await load(i)
            guard i == index else { return }
            guard !p.isEmpty else { error = "This chapter has no pages."; return }
            let first = min(max(0, start), p.count - 1)
            pages = p
            // The list has to exist before it can be asked to show a page of it.
            try? await Task.sleep(for: .milliseconds(50))
            guard i == index else { return }
            page = spreads.first { $0.contains(first) }?.first ?? first
        } catch { if i == index, !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func go(_ i: Int, page p: Int = 0) {
        guard chapters.indices.contains(i) else { return }
        if i == index, p > 0, pages.indices.contains(p) { page = spreads.first { $0.contains(p) }?.first ?? p; return }
        index = i
        start = p
        Task { await open() }
    }
    private func turn(_ by: Int) {
        let stops = spreads.map { $0[0] } + [pages.count]
        guard let at = stops.lastIndex(where: { $0 <= page ?? 0 }) else { return }
        if stops.indices.contains(at + by) { withAnimation(.easeOut(duration: 0.25)) { page = stops[at + by] } }
        else { go(index + by) }
    }
    /// Share of the width that was touched, or nil where a touch cannot turn a page.
    private func tap(_ x: Double?) {
        if let x, x < 0.25 || x > 0.75 { turn((x > 0.5) != manga.rtl ? 1 : -1); return }
        withAnimation(.easeOut(duration: 0.2)) { bars.toggle() }
    }

    private var markHere: MangaMark? {
        guard let marks, chapters.indices.contains(index) else { return nil }
        let shown = manga.mode.isSpread ? spreads.first { $0.contains(current) } ?? [current] : [current]
        return marks.list().first { $0.chapterId == chapters[index].id && shown.contains($0.page - 1) }
    }

    // MARK: Bars

    private var top: some View {
        HStack(spacing: 2) {
            ReaderIcon(name: "xmark", label: "Close") { dismiss() }
            Button { panel = .chapters } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) { Text(chapters[index].title).font(.subheadline.weight(.semibold)); if chapters.count > 1 { Image(systemName: "chevron.down").font(.caption2.weight(.bold)) } }
                    if chapters.count > 1 { Text("\(index + 1) of \(chapters.count) · \(title)").font(.caption2).foregroundStyle(.white.opacity(0.65)) }
                }
                .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(chapters.count < 2)
            if let marks {
                let here = markHere
                ReaderIcon(name: here == nil ? "bookmark" : "bookmark.fill", label: here == nil ? "Bookmark this page" : "Remove the bookmark") {
                    if let here { MangaShelf.shared.unmark(here) } else { marks.add(index, current, pages.count) }
                }
                .disabled(pages.isEmpty)
                ReaderIcon(name: "list.star", label: "Bookmarks") { panel = .marks }
            }
            ReaderIcon(name: hidesTracks ? "eye.slash.fill" : "eye", label: hidesTracks ? "Private reading is on" : "Read privately") { isPrivate.toggle() }.disabled(manga.privateReading)
            ReaderIcon(name: isNight ? "moon.fill" : "moon", label: "Night reading") { panel = .night }
            ReaderIcon(name: "gearshape", label: "Reader settings") { panel = .settings }
        }
        .foregroundStyle(.white).padding(.horizontal, 6).frame(height: 50).background { Color(hex: "#0b0b0d").opacity(0.93).ignoresSafeArea(edges: .top) }
    }
    private var bottom: some View {
        HStack(spacing: 6) {
            ReaderIcon(name: "backward.end", label: "Previous chapter") { go(index - 1) }.disabled(index == 0)
            Text("\(Int(drag ?? Double(current)) + 1)").font(.caption.monospacedDigit()).frame(minWidth: 24)
            Slider(value: Binding { drag ?? Double(current) } set: { drag = $0 }, in: 0...Double(max(1, pages.count - 1)), step: 1) { on in
                guard !on, let d = drag else { return }
                let p = Int(d)
                page = spreads.first { $0.contains(p) }?.first ?? p
                drag = nil
            }
            .tint(Theme.accent).disabled(pages.count < 2).accessibilityLabel("Page").accessibilityValue("\(current + 1) of \(pages.count)")
            Text("\(pages.count)").font(.caption.monospacedDigit()).frame(minWidth: 24)
            ReaderIcon(name: "forward.end", label: "Next chapter") { go(index + 1) }.disabled(index + 1 >= chapters.count)
        }
        .foregroundStyle(.white).padding(.horizontal, 8).frame(height: 54).background(Color(hex: "#0b0b0d").opacity(0.93), in: .rect(cornerRadius: 27))
        .overlay { RoundedRectangle(cornerRadius: 27).stroke(.white.opacity(0.1)) }
        .frame(maxWidth: 560).padding(.horizontal, 12).padding(.bottom, 8)
    }
    private var arrows: some View {
        let forwardLeft = manga.rtl && manga.mode != .long
        let back = arrow(manga.mode == .long ? "chevron.up" : forwardLeft ? "chevron.right" : "chevron.left", "Previous page", -1)
        let ahead = arrow(manga.mode == .long ? "chevron.down" : forwardLeft ? "chevron.left" : "chevron.right", "Next page", 1)
        return Group {
            switch manga.navPos {
            case .right, .left:
                VStack(spacing: 8) { back; ahead }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: manga.navPos == .right ? .bottomTrailing : .bottomLeading)
            case .bottom: HStack(spacing: 10) { if forwardLeft { ahead; back } else { back; ahead } }.frame(maxHeight: .infinity, alignment: .bottom)
            case .sides: HStack { if forwardLeft { ahead } else { back }; Spacer(); if forwardLeft { back } else { ahead } }
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 76)
    }
    private func arrow(_ icon: String, _ label: String, _ by: Int) -> some View {
        Button { turn(by) } label: {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 46, height: 46).background(.black.opacity(0.62), in: .circle).overlay { Circle().stroke(.white.opacity(0.16)) }
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

private struct StripPage: View {
    var page: ComicPage
    var crop: Bool
    var invert: Bool
    var seen: (CGSize) -> Void
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable() }
            else if failed { Button("Page could not be loaded. Try again", systemImage: "arrow.clockwise") { Task { await load() } } }
            else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("Page \(page.id + 1)")
        .task(id: [crop, invert]) { await load() }
        // A long chapter would otherwise hold every page in memory; the measured ratio keeps its place.
        .onDisappear { image = nil }
    }
    private func load() async {
        failed = false
        let i = await page.image(crop: crop, invert: invert)
        guard !Task.isCancelled else { return }
        image = i
        failed = i == nil
        if let s = i?.size { seen(s) }
    }
}

/// One page or two side by side, which can be zoomed as one picture.
private struct SpreadPage: View {
    var pages: [ComicPage]
    var prefs: MangaPrefs
    var invert: Bool
    var seen: (Int, CGSize) -> Void
    var tapped: (Double?) -> Void
    @State private var images: [UIImage] = []
    @State private var failed = false
    private struct Key: Equatable { var ids: [Int]; var crop: Bool; var invert: Bool }
    var body: some View {
        ZStack {
            if images.count == pages.count {
                ZoomImage(images: prefs.rtl ? images.reversed() : images, gap: prefs.mode == .double ? prefs.doubleGap : 0, fit: prefs.fit, zoom: prefs.zoom, startsRight: prefs.rtl, tapped: tapped)
            } else if failed { Button("Page could not be loaded. Try again", systemImage: "arrow.clockwise") { Task { await load() } } }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect).onTapGesture { tapped(nil) } }
        }
        .accessibilityLabel("Page \(pages.map { String($0.id + 1) }.joined(separator: " and "))")
        .task(id: Key(ids: pages.map(\.id), crop: prefs.cropBorders, invert: invert)) { await load() }
        .onDisappear { images = [] }
    }
    private func load() async {
        failed = false
        var found: [UIImage] = []
        for p in pages {
            guard let i = await p.image(crop: prefs.cropBorders, invert: invert) else { failed = !Task.isCancelled; return }
            found.append(i)
        }
        guard !Task.isCancelled else { return }
        images = found
        for (p, i) in zip(pages, found) { seen(p.id, i.size) }
    }
}

private struct ZoomImage: UIViewRepresentable {
    /// From left to right.
    var images: [UIImage]
    var gap: CGFloat
    var fit: MangaPrefs.Fit
    var zoom: Double
    /// A page wider than the screen starts where it is read first.
    var startsRight: Bool
    var tapped: (Double?) -> Void

    final class ScrollView: UIScrollView, UIScrollViewDelegate {
        let sheet = UIView()
        var views: [UIImageView] = []
        var page: ZoomImage?
        private var laid: CGSize = .zero
        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            maximumZoomScale = 4
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            addSubview(sheet)
            let two = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            two.numberOfTapsRequired = 2
            let one = UITapGestureRecognizer(target: self, action: #selector(tapped))
            one.require(toFail: two)
            addGestureRecognizer(two)
            addGestureRecognizer(one)
        }
        required init?(coder: NSCoder) { fatalError() }

        func show(_ p: ZoomImage) {
            let same = page.map { $0.images == p.images && $0.gap == p.gap && $0.fit == p.fit && $0.zoom == p.zoom } ?? false
            page = p
            guard !same else { return }
            views.forEach { $0.removeFromSuperview() }
            views = p.images.map { let v = UIImageView(image: $0); v.contentMode = .scaleToFill; sheet.addSubview(v); return v }
            laid = .zero
            setNeedsLayout()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            if laid != bounds.size, let page, bounds.width > 0 { laid = bounds.size; arrange(page) }
            center()
        }
        /// Pages of a spread get the same height, and the whole is sized by the chosen fit.
        private func arrange(_ p: ZoomImage) {
            zoomScale = 1
            let sizes = p.images.map { $0.size.height > 0 ? $0.size : CGSize(width: 1, height: 1) }
            let wide = sizes.reduce(0) { $0 + $1.width / $1.height }, gap = p.gap * CGFloat(sizes.count - 1)
            let byWidth = (bounds.width - gap) / wide
            var height: CGFloat
            switch p.fit {
            case .width: height = byWidth
            case .height: height = min(bounds.height, byWidth)
            case .original: height = sizes[0].height * p.images[0].scale / max(1, traitCollection.displayScale)
            }
            height *= p.zoom
            var x: CGFloat = 0
            for (v, s) in zip(views, sizes) {
                v.frame = CGRect(x: x, y: 0, width: height * s.width / s.height, height: height)
                x += v.frame.width + p.gap
            }
            sheet.frame = CGRect(x: 0, y: 0, width: x - p.gap, height: height)
            contentSize = sheet.frame.size
            center()
            contentOffset = CGPoint(x: contentSize.width > bounds.width ? (p.startsRight ? contentSize.width - bounds.width : 0) : -contentInset.left, y: -contentInset.top)
        }
        private func center() {
            let i = UIEdgeInsets(top: max(0, (bounds.height - contentSize.height) / 2), left: max(0, (bounds.width - contentSize.width) / 2), bottom: 0, right: 0)
            if abs(i.top - contentInset.top) > 0.5 || abs(i.left - contentInset.left) > 0.5 { contentInset = i }
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { sheet }
        func scrollViewDidZoom(_ s: UIScrollView) { center() }
        @objc private func tapped(_ g: UITapGestureRecognizer) {
            page?.tapped(zoomScale > 1.01 ? nil : (g.location(in: self).x - bounds.minX) / max(1, bounds.width))
        }
        @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
            if zoomScale > 1 { return setZoomScale(1, animated: true) }
            let p = g.location(in: sheet), s = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height), animated: true)
        }
    }
    func makeUIView(context: Context) -> ScrollView { ScrollView() }
    func updateUIView(_ v: ScrollView, context: Context) { v.show(self) }
}

private struct MangaChapterPanel: View {
    var chapters: [MangaReader.Chapter]
    var current: Int
    var open: (Int) -> Void
    var body: some View {
        ScrollViewReader { r in
            ReaderPanel(title: "Chapters") {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                        Button { open(i) } label: {
                            HStack(spacing: 14) {
                                Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(i == current ? Theme.accent : Theme.subtle).frame(minWidth: 26, alignment: .trailing)
                                Text(c.title).font(.subheadline.weight(i == current ? .semibold : .regular)).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).frame(minHeight: 46).background(i == current ? Theme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 10)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).id(i)
                    }
                }
            }
            .onAppear { r.scrollTo(current, anchor: .center) }
        }
    }
}

/// Bookmarked pages, the newest first.
struct MangaMarkPanel: View {
    var marks: [MangaMark]
    var open: (MangaMark) -> Void
    /// The chapter may be gone, or come from other translators.
    var known: (MangaMark) -> Bool
    var body: some View {
        ReaderPanel(title: "Bookmarks") {
            LazyVStack(alignment: .leading, spacing: 10) {
                if marks.isEmpty { EmptyNote(text: "Bookmark a page with the button at the top of the reader.") }
                ForEach(marks) { m in MangaMarkRow(mark: m) { open(m) }.disabled(!known(m)).opacity(known(m) ? 1 : 0.5) }
            }
        }
    }
}
struct MangaMarkRow: View {
    var mark: MangaMark
    var showsTitle = false
    var open: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if showsTitle { RemoteImage(mark.cover, side: 60, placeholder: "book.pages").frame(width: 42, height: 60).background(Theme.elevated).clipShape(.rect(cornerRadius: Theme.radius(6))) }
                    VStack(alignment: .leading, spacing: 3) {
                        if showsTitle { Text(mark.title).font(.caption.weight(.semibold)).foregroundStyle(Theme.accent).lineLimit(1) }
                        Text(mark.name).font(.subheadline.weight(.medium)).lineLimit(2)
                        Text("Page \(mark.page) of \(mark.totalPages) · \(Date(timeIntervalSince1970: mark.createdAt / 1000).formatted(.dateTime.day().month().year()))").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                }
                .multilineTextAlignment(.leading).padding(12).background(Theme.elevated.opacity(0.6), in: .rect(cornerRadius: Theme.radius(12))).contentShape(.rect)
            }
            .buttonStyle(.plain)
            Menu {
                Button("Rename", systemImage: "pencil") { NameQuestion.shared.ask("Rename bookmark", mark.name) { MangaShelf.shared.rename(mark, $0) } }
                Button("Remove bookmark", systemImage: "trash", role: .destructive) { MangaShelf.shared.unmark(mark) }
            } label: { Image(systemName: "ellipsis").frame(width: 40, height: 44).contentShape(.rect) }
                .foregroundStyle(Theme.muted).accessibilityLabel("Bookmark options")
        }
    }
}

// MARK: Settings

/// The desktop's reader settings, under the same headings.
struct MangaSettings: View {
    enum Part: String, CaseIterable {
        case mode = "Reading mode", direction = "Direction", fit = "Fit", arrows = "Arrows", background = "Background", zoom = "Zoom", night = "Night reading"
        var icon: String {
            switch self {
            case .mode: "reading-mode"; case .direction: "flip-direction"; case .fit: "image-position"; case .arrows: "arrows"
            case .background: "layout-single"; case .zoom: "zoom"; case .night: "brightness"
            }
        }
    }
    @State private var prefs = ReaderPrefs.shared
    @State private var part = Part.mode
    var body: some View {
        VStack(spacing: 0) {
            ReaderPanel(title: "Reader settings") {
                VStack(alignment: .leading, spacing: 20) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Part.allCases, id: \.self) { p in
                                Button { part = p } label: {
                                    VStack(spacing: 4) {
                                        Image(p.icon).resizable().scaledToFit().frame(width: 28, height: 28)
                                        Text(p.rawValue).font(.caption2.weight(.medium)).lineLimit(1)
                                    }
                                    .foregroundStyle(part == p ? Theme.accent : Theme.muted).padding(.horizontal, 8).frame(minWidth: 72, minHeight: 60)
                                    .background(part == p ? Theme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 12)).contentShape(.rect)
                                }
                                .buttonStyle(.plain).accessibilityAddTraits(part == p ? .isSelected : [])
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    SettingGroup(title: part.rawValue) { content }
                }
                .padding(.bottom, 20)
            }
        }
    }
    @ViewBuilder private var content: some View {
        switch part {
        case .mode:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                ForEach(MangaPrefs.Mode.allCases, id: \.self) { m in
                    OptionCard(title: m.name, icon: m.icon, isTurned: m == .horizontal, isOn: prefs.manga.mode == m) { prefs.manga.mode = m }
                }
            }
            if prefs.manga.mode.isSpread {
                if prefs.manga.mode == .double {
                    RangeRow(title: "Gap between pages", value: $prefs.manga.doubleGap, range: 0...48, step: 2, show: { "\(Int($0)) px" })
                    SwitchRow(title: "First page alone", note: "Keeps the cover apart, so the pages after it pair up as printed.", isOn: $prefs.manga.singleCover)
                }
                SwitchRow(title: "Smart spreads", note: "Shows a wide double page by itself.", isOn: $prefs.manga.smartSpreads)
            }
        case .direction:
            HStack(spacing: 10) {
                OptionCard(title: "Left to right", icon: "book-ltr", isOn: !prefs.manga.rtl) { prefs.manga.rtl = false }
                OptionCard(title: "Right to left", icon: "book-rtl", isOn: prefs.manga.rtl) { prefs.manga.rtl = true }
            }
            SwitchRow(title: "Auto next chapter", note: "Opens the next chapter after the last page.", isOn: $prefs.manga.autoNextChapter)
            SwitchRow(title: "Chapter-finished hint", isOn: Binding { !prefs.manga.hideChapterEndHint } set: { prefs.manga.hideChapterEndHint = !$0 })
            SwitchRow(title: "Private reading", note: "Reads without saving progress or history.", isOn: $prefs.manga.privateReading)
        case .fit:
            HStack(spacing: 10) {
                OptionCard(title: "Fit width", icon: "fit-width", isOn: prefs.manga.fit == .width) { prefs.manga.fit = .width }
                OptionCard(title: "Fit height", icon: "fit-height", isOn: prefs.manga.fit == .height) { prefs.manga.fit = .height }
                OptionCard(title: "Original", icon: "image-position", isOn: prefs.manga.fit == .original) { prefs.manga.fit = .original }
            }
            if prefs.manga.mode.isStrip { Text("The strips always fill the screen. Fit applies to Single, Double and Book.").font(.caption).foregroundStyle(Theme.muted) }
            SwitchRow(title: "Crop blank borders", note: "Cuts even margins, so the drawing is larger.", isOn: $prefs.manga.cropBorders)
        case .arrows:
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(MangaPrefs.Arrows.allCases, id: \.self) { a in
                    OptionCard(title: a.name, symbol: a == .right ? "arrow.down.right" : a == .left ? "arrow.down.left" : a == .bottom ? "arrow.down" : "arrow.left.and.right", isOn: prefs.manga.navPos == a) { prefs.manga.navPos = a }
                }
            }
            SwitchRow(title: "Focus mode", note: "Hides the arrows, and the bars as soon as you read on. Tap the page to bring the bars back.", isOn: $prefs.manga.focusMode)
        case .background:
            HStack(spacing: 10) {
                ForEach(MangaPrefs.Background.allCases, id: \.self) { b in
                    let on = prefs.manga.bg == b
                    Button { prefs.manga.bg = b } label: {
                        Text(b.name).font(.subheadline.weight(.medium)).foregroundStyle(b == .light ? Color.black : .white).frame(maxWidth: .infinity, minHeight: 72)
                            .background(Color(hex: b == .gray ? "#404040" : b.hex), in: .rect(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).stroke(on ? Theme.accent : Theme.edge, lineWidth: on ? 2 : 1) }
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        case .zoom:
            RangeRow(title: "Zoom", value: $prefs.manga.zoom, range: 0.5...3, step: 0.1, show: { "\(Int(($0 * 100).rounded()))%" })
            OptionRow(options: [0.5, 1, 1.5, 2, 3].map { ($0, "\(Int($0 * 100))%") }, value: $prefs.manga.zoom)
            Text("Pinch or double tap a page for a closer look at any time in Single, Double and Book.").font(.caption).foregroundStyle(Theme.muted)
        case .night: NightSettings()
        }
    }
}

struct NightSettings: View {
    @State private var prefs = ReaderPrefs.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            OptionRow(options: [(.off, "Off"), (.on, "On"), (.scheduled, "Scheduled")], value: $prefs.night.mode)
            if prefs.night.mode == .scheduled {
                HStack(spacing: 20) { time("From", $prefs.night.start); time("To", $prefs.night.end); Spacer() }
            }
            if prefs.night.mode != .off {
                RangeRow(title: "Brightness", symbol: "sun.min", value: $prefs.night.brightness, range: 20...100, step: 5, show: { "\(Int($0))%" })
                RangeRow(title: "Warmth", symbol: "flame", value: $prefs.night.warmth, range: 0...100, step: 5, show: { "\(Int($0))%" })
                SwitchRow(title: "Invert colors", isOn: $prefs.night.inverted)
            }
            Text("Only the displayed pages change. Cached pictures stay original.").font(.caption).foregroundStyle(Theme.muted)
        }
    }
    private func time(_ title: String, _ minutes: Binding<Int>) -> some View {
        DatePicker(title, selection: Binding {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date()
        } set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }, displayedComponents: .hourAndMinute).fixedSize().font(.subheadline)
    }
}
