import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// A paragraph by its text, and which one it is when the same words occur more than once.
struct PassageKey: Equatable {
    var text: String
    var turn: Int
    init(_ paragraphs: [String], _ line: Int) {
        text = paragraphs[line]
        turn = paragraphs[..<line].reduce(0) { $0 + ($1 == paragraphs[line] ? 1 : 0) }
    }
    /// The line a page's own paragraph stands for.
    static func line(_ text: String, _ turn: Int, in paragraphs: [String]) -> Int? {
        var left = turn, last: Int?
        for (i, p) in paragraphs.enumerated() where p == text { last = i; if left == 0 { return i }; left -= 1 }
        return last ?? paragraphs.firstIndex { !$0.isEmpty && (text.contains($0) || $0.contains(text)) }
    }
}

/// A part of a paragraph with the colour of a highlight.
struct PaintedPassage: Equatable {
    var note: String
    var key: PassageKey
    var start: Int
    var end: Int
    var color: String
    var density: Double

    static func all(_ notes: [BookNote], in paragraphs: [String]) -> [PaintedPassage] {
        notes.flatMap { n -> [PaintedPassage] in
            func passage(_ line: Int, _ start: Int, _ end: Int) -> PaintedPassage? {
                guard paragraphs.indices.contains(line), start < end else { return nil }
                return PaintedPassage(note: n.id, key: PassageKey(paragraphs, line), start: start, end: end, color: n.color, density: n.density)
            }
            let direct = n.ranges.compactMap { passage($0.line, $0.start, $0.end) }
            guard n.reference, !n.text.isEmpty else { return direct }
            var out = direct
            for (i, p) in paragraphs.enumerated() {
                for r in places(of: n.text, in: p) where !n.ranges.contains(where: { $0.line == i && $0.start < r.upperBound && $0.end > r.lowerBound }) {
                    if let x = passage(i, r.lowerBound, r.upperBound) { out.append(x) }
                }
            }
            return out
        }
    }
    /// Whole words only, without regard to case and accents, as referenceRanges in src/views/ebook/harbor-reader.tsx.
    static func places(of words: String, in text: String) -> [Range<Int>] {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines), t = text as NSString
        func isWord(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        var out: [Range<Int>] = [], from = 0
        while from < t.length, !words.isEmpty {
            let r = t.range(of: words, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: t.length - from))
            guard r.location != NSNotFound, r.length > 0 else { break }
            let end = r.location + r.length
            if !(isWord(words.first) && isWord(t.substring(to: r.location).last)), !(isWord(words.last) && isWord(t.substring(from: end).first)) { out.append(r.location..<end) }
            from = end
        }
        return out
    }
}

struct BookReader: View {
    enum Panel: String, Identifiable { case chapters, search, bookmarks, notes, settings, voices; var id: String { rawValue } }
    var target: BookTarget
    /// A chapter the user picked; otherwise the reader opens where the user stopped.
    var first: Int?
    var listen = false
    @State var panel: Panel?
    @State private var prefs = ReaderPrefs.shared
    @State private var narrator = Narrator.shared
    @State private var shelf = BookShelf.shared
    @State private var notes = BookNotes.shared
    @State private var painted: [PaintedPassage] = []
    @State private var editing: BookNote?
    @State private var remote = PageRemote()
    @State private var book: ReadableBook?
    @State private var chapters: [BookChapter] = []
    @State private var content: BookContent?
    @State private var paragraphs: [String] = []
    @State private var language = "en"
    @State private var error: String?
    @State private var chapter = 0
    @State private var fraction = 0.0
    @State private var startLine: Int?
    @State private var tracked: Int?
    @State private var bars = true
    @State private var savedMark = false
    @Environment(\.dismiss) private var dismiss

    private var paper: (desk: String, page: String, ink: String, muted: String) { prefs.book.background.colors }
    private var ink: Color { Color(hex: paper.ink) }
    private var isListening: Bool { narrator.isActive && narrator.book?.id == book?.id && book != nil }
    private var marked: PassageKey? {
        if isListening, narrator.chapter == chapter, narrator.paragraphs.indices.contains(narrator.line) { return PassageKey(narrator.paragraphs, narrator.line) }
        return tracked.flatMap { paragraphs.indices.contains($0) ? PassageKey(paragraphs, $0) : nil }
    }
    private var progress: Double {
        isListening && !narrator.paragraphs.isEmpty ? Double(narrator.line) / Double(max(1, narrator.paragraphs.count - 1)) : fraction
    }
    private var isRightToLeft: Bool {
        switch prefs.book.direction { case .rtl: true; case .ltr: false; case .auto: ["ar", "he", "fa", "ur"].contains(language.prefix(2)) }
    }

    var body: some View {
        GeometryReader { g in
            let full = CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing, height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom)
            ZStack {
                Color(hex: prefs.book.mode == .book ? paper.page : paper.desk).ignoresSafeArea()
                if let error { SourceProblem(text: error) { book == nil ? await load() : await show() }.padding() }
                else if let content, let book {
                    BookPage(content: content, root: book.root, prefs: prefs.book, isRightToLeft: isRightToLeft, size: full,
                             top: g.safeAreaInsets.top + 58, bottom: g.safeAreaInsets.bottom + 84, start: fraction,
                             startAt: startLine.flatMap { paragraphs.indices.contains($0) ? PassageKey(paragraphs, $0) : nil }, marked: marked, painted: painted, remote: remote,
                             moved: moved, tapped: tapped, jump: jump, picked: picked) { id in editing = mine.first { $0.id == id } }
                        .id(chapter)
                        .brightness(max(0, prefs.book.brightness - 100) / 200)
                        .ignoresSafeArea()
                } else { ProgressView().tint(ink) }
                if prefs.book.brightness < 100 { Color.black.opacity((100 - prefs.book.brightness) / 100).ignoresSafeArea().allowsHitTesting(false) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) { if bars || content == nil { top.transition(.move(edge: .top).combined(with: .opacity)) } }
            .overlay(alignment: .bottom) { if bars { bottom.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        }
        .statusBarHidden(!bars)
        .preferredColorScheme(prefs.book.background == .light ? .light : .dark)
        .sheet(item: $panel) { p in
            sheet(p).presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium)).presentationBackground(Theme.surface).environment(\.colorScheme, Theme.scheme).fontDesign(Theme.look.text)
        }
        .sheet(item: $editing) { n in
            if let book { NoteEditor(note: n, book: book.id, title: book.title).presentationBackground(Theme.surface).environment(\.colorScheme, Theme.scheme).fontDesign(Theme.look.text) }
        }
        .onChange(of: mine) { paint() }
        .onChange(of: narrator.chapter) { _, i in
            if isListening, i != chapter { fraction = 0; chapter = i; Task { await show() } }
        }
        .sensoryFeedback(.success, trigger: savedMark) { _, new in new }
        .task { await load() }
    }

    // MARK: Bars

    private var top: some View {
        HStack(spacing: 2) {
            icon("xmark", "Close") { dismiss() }
            icon("list.bullet", "Chapters") { panel = .chapters }.disabled(chapters.isEmpty)
            VStack(spacing: 1) {
                Text(chapters.indices.contains(chapter) ? chapters[chapter].title : book?.title ?? "").font(.subheadline.weight(.semibold))
                if !chapters.isEmpty { Text("\(chapter + 1) / \(chapters.count)  ·  \(book?.title ?? "")").font(.caption2).foregroundStyle(Color(hex: paper.muted)) }
            }
            .lineLimit(1).frame(maxWidth: .infinity)
            icon("magnifyingglass", "Search chapter") { panel = .search }
            icon("book.closed", "Bookmarks and notes") { panel = .bookmarks }
            icon("textformat.size", "Reading settings") { panel = .settings }
        }
        .foregroundStyle(ink).padding(.horizontal, 6).frame(height: 50)
        .background { Color(hex: paper.page).opacity(0.96).ignoresSafeArea(edges: .top) }
        .overlay(alignment: .bottom) { ink.opacity(0.1).frame(height: 1) }
    }
    private var bottom: some View {
        VStack(spacing: 2) {
            if isListening { listening }
            HStack(spacing: 2) {
                icon("chevron.backward.2", "Previous chapter") { go(chapter - 1) }.disabled(chapter == 0)
                icon(savedMark ? "bookmark.fill" : "bookmark", "Bookmark this passage") { Task { await bookmark() } }
                if prefs.book.mode == .book { icon("chevron.backward", "Previous page") { turn(-1) } }
                if isListening, narrator.phase == .loading { ProgressView().tint(ink).frame(width: 44, height: 44) }
                else {
                    icon(isListening ? narrator.phase == .speaking ? "pause.fill" : "play.fill" : "headphones", isListening ? narrator.phase == .speaking ? "Pause" : "Play" : "Listen to this chapter") {
                        if isListening { narrator.toggle() } else { Task { await startListening() } }
                    }
                    .disabled(content == nil)
                }
                if prefs.book.mode == .book { icon("chevron.forward", "Next page") { turn(1) } }
                icon("person.wave.2", "Narration voice") { panel = .voices }
                Text(progress, format: .percent.precision(.fractionLength(0))).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Color(hex: paper.muted)).frame(minWidth: 40)
                icon("chevron.forward.2", "Next chapter") { go(chapter + 1) }.disabled(chapter + 1 >= chapters.count)
            }
        }
        .foregroundStyle(ink).padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color(hex: paper.page), in: .rect(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).stroke(ink.opacity(0.14)) }
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        .frame(maxWidth: 520).padding(.horizontal, 12).padding(.bottom, 8)
    }
    private var listening: some View {
        VStack(spacing: 0) {
            if let t = narrator.error ?? narrator.notice { Text(t).font(.caption).foregroundStyle(Theme.accent).multilineTextAlignment(.center).padding(.horizontal, 8).padding(.top, 6) }
            HStack(spacing: 6) {
                icon("backward.end", "Previous paragraph") { narrator.skip(-1) }
                Text(Self.clock(narrator.times.now)).font(.caption2.monospacedDigit())
                LineSlider(line: narrator.line, count: narrator.paragraphs.count) { narrator.jump(line: $0) }.tint(Theme.accent)
                Text(Self.clock(narrator.times.total)).font(.caption2.monospacedDigit())
                icon("forward.end", "Next paragraph") { narrator.skip(1) }
                icon("stop.fill", "Stop listening") { narrator.stop() }
            }
        }
    }
    private struct LineSlider: View {
        var line: Int
        var count: Int
        var seek: (Int) -> Void
        @State private var drag: Double?
        var body: some View {
            // The seek waits for the finger to lift, so a drag does not ask for every passage it crosses.
            Slider(value: Binding { drag ?? Double(line) } set: { drag = $0 }, in: 0...Double(max(1, count - 1))) { on in
                if !on, let d = drag { seek(Int(d.rounded())); drag = nil }
            }
            .disabled(count < 2).accessibilityLabel("Place in the chapter")
        }
    }
    private static func clock(_ s: Double) -> String { s.isFinite ? Duration.seconds(max(0, s)).formatted(.time(pattern: s >= 3600 ? .hourMinuteSecond : .minuteSecond)) : "" }
    private func icon(_ name: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        ReaderIcon(name: name, label: label, run: run)
    }

    // MARK: Panels

    @ViewBuilder private func sheet(_ p: Panel) -> some View {
        switch p {
        case .chapters: ChapterPanel(chapters: chapters, current: chapter) { go($0); panel = nil }
        case .search: SearchPanel(paragraphs: paragraphs) { see(line: $0); panel = nil }
        case .bookmarks, .notes:
            BookmarkPanel(showsNotes: p == .notes, marks: book.flatMap { shelf.marks[$0.id] } ?? [], notes: mine, open: { see($0.chapterId, $0.line) }, read: { see($0.chapterId, $0.ranges.first?.line ?? 0) }) { n in
                panel = nil
                // One sheet has to be gone before the next can open.
                Task { try? await Task.sleep(for: .milliseconds(600)); editing = n }
            } remove: { n in if let book { notes.remove(n, from: book.id) } }
        case .settings: BookSettings()
        case .voices: VoicePanel()
        }
    }

    private func see(_ id: String, _ line: Int) {
        panel = nil
        guard let i = ReadableBook.find(id, in: chapters) else { return }
        if i == chapter { see(line: line) } else { go(i, line: line) }
    }

    // MARK: Highlights

    private var mine: [BookNote] { book.flatMap { notes.notes[$0.id] } ?? [] }
    private func paint() {
        painted = chapters.isEmpty ? [] : PaintedPassage.all(mine.filter { ReadableBook.find($0.chapterId, in: chapters) == chapter }, in: paragraphs)
    }
    /// The user marked words on the page.
    private func picked(_ parts: [PagePick], _ writes: Bool) {
        guard let book, chapters.indices.contains(chapter) else { return }
        let c = chapters[chapter]
        var ranges: [BookNote.Range] = [], words: [String] = []
        for p in parts {
            guard let line = PassageKey.line(p.text, p.turn, in: paragraphs) else { continue }
            let whole = p.text as NSString
            guard p.start < p.end, p.end <= whole.length else { continue }
            let said = whole.substring(with: NSRange(location: p.start, length: p.end - p.start))
            var start = p.start
            if paragraphs[line] != p.text {
                let r = (paragraphs[line] as NSString).range(of: said)
                guard r.location != NSNotFound else { continue }
                start = r.location
            }
            ranges.append(.init(line: line, start: start, end: start + (said as NSString).length))
            words.append(said)
        }
        guard !ranges.isEmpty else { return }
        let now = HarborSync.now
        let n = BookNote(id: "an" + String(Int(now), radix: 36), chapterId: c.id, chapterLabel: c.title, volumeLabel: c.volume ?? "Chapters", ranges: ranges,
                         text: words.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), color: BookNote.inks[0], density: 58, title: "", body: "", tags: [], reference: false, createdAt: now)
        notes.put(n, in: book.id)
        if writes { editing = n }
    }

    // MARK: Loading

    private func load() async {
        error = nil
        do {
            let b = try await target.resolve()
            chapters = try await b.load()
            guard !chapters.isEmpty else { error = "This book has no chapters."; return }
            book = b
            if isListening { chapter = narrator.chapter; startLine = narrator.line } else if let first { chapter = min(first, chapters.count - 1) } else { restore(b) }
            await show()
            if listen, !isListening { await startListening() }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func restore(_ b: ReadableBook) {
        struct Old: Decodable { var chapter: Int; var fraction: Double }
        if let p = shelf.places[b.id] {
            guard let i = ReadableBook.find(p.chapterId, in: chapters, fraction: (p.chapterProgress ?? 0) / 100) ?? p.chapterIndex.flatMap({ chapters.indices.contains($0) ? $0 : nil }) else { return }
            chapter = i
            fraction = chapters[i].id == p.chapterId ? (p.chapterProgress ?? 0) / 100 : 0
            // A line is the same passage on every screen; a share of the height is not.
            if b.root == nil, let l = p.line, l > 0 { startLine = l }
        } else if case .file(let f, _) = target, let d = UserDefaults.standard.data(forKey: "book.\(f.lastPathComponent)"),
                  let p = try? JSONDecoder().decode(Old.self, from: d), chapters.indices.contains(p.chapter) {
            // Places saved by the first version of the app.
            chapter = p.chapter
            fraction = p.fraction
        }
    }
    private func show() async {
        guard let book, chapters.indices.contains(chapter) else { return }
        let i = chapter
        content = nil
        painted = []
        tracked = nil
        savedMark = false
        error = nil
        do {
            let c = try await book.content(chapters[i])
            let text: [String]
            switch c {
            case .text(let p, _): text = p
            case .page(let file): text = await Task.detached { (try? Data(contentsOf: file)).map { HTMLText.paragraphs(HTMLText.read($0)) } ?? [] }.value
            }
            guard i == chapter else { return }
            paragraphs = text
            if !text.isEmpty { language = Narrator.language(text) }
            narrator.prepare(language: language)
            paint()
            content = c
        } catch { if i == chapter, !Task.isCancelled { self.error = error.localizedDescription } }
    }

    // MARK: Moving

    private func startListening() async {
        guard let book else { return }
        var line = tracked
        if line == nil, fraction > 0 || startLine != nil { line = await topLine() }
        narrator.start(book, chapters, chapter: chapter, fraction: fraction, line: line)
    }
    private func topLine() async -> Int? {
        guard let (text, turn) = await remote.top() else { return nil }
        return PassageKey.line(text, turn, in: paragraphs)
    }
    private func bookmark() async {
        guard let book, chapters.indices.contains(chapter), !paragraphs.isEmpty else { return }
        let top = await topLine()
        if shelf.places[book.id] == nil { save(fraction, top) }
        let line = min(paragraphs.count - 1, top ?? Int(fraction * Double(paragraphs.count - 1)))
        shelf.mark(book.id, chapters[chapter], line: line, preview: paragraphs[line])
        withAnimation { savedMark = true }
        try? await Task.sleep(for: .seconds(1.5))
        withAnimation { savedMark = false }
    }
    private func see(line: Int) {
        guard paragraphs.indices.contains(line) else { return }
        if isListening { narrator.jump(line: line) } else { remote.show(PassageKey(paragraphs, line)) }
    }
    private func turn(_ by: Int) {
        if !remote.turn(by) { go(chapter + by, atEnd: by < 0) }
    }
    private func go(_ i: Int, line: Int? = nil, atEnd: Bool = false) {
        guard chapters.indices.contains(i) else { return }
        if isListening {
            if i == narrator.chapter { narrator.jump(line: line ?? 0) } else { fraction = 0; startLine = line; narrator.jump(chapter: i, line: line) }
            return
        }
        fraction = atEnd ? 1 : 0
        startLine = line
        chapter = i
        save(fraction, line)
        Task { await show() }
    }
    /// True when a tapped link leads to another chapter, which is then opened.
    private func jump(_ link: URL) -> Bool {
        guard let i = book?.follow(link, chapter), i != chapter else { return false }
        go(i)
        return true
    }
    private func tapped(_ hit: (text: String, turn: Int)?, _ x: Double) {
        if prefs.book.mode == .book, x < 0.24 || x > 0.76 { turn((x > 0.5) != isRightToLeft ? 1 : -1); return }
        if prefs.book.lineTrack, let hit, let l = PassageKey.line(hit.text, hit.turn, in: paragraphs) {
            if isListening { narrator.jump(line: l) } else { tracked = tracked == l ? nil : l }
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { bars.toggle() }
    }
    private func moved(_ f: Double) {
        fraction = f
        // Focus mode clears the page as soon as the reader moves on.
        if prefs.book.focusMode, bars, !isListening { withAnimation(.easeOut(duration: 0.2)) { bars = false } }
        guard !isListening else { return }
        Task { save(f, book?.root == nil ? await topLine() : nil) }
    }
    private func save(_ f: Double, _ line: Int?) {
        // While it is read aloud, the voice keeps the place.
        guard let book, !isListening, chapters.indices.contains(chapter) else { return }
        shelf.record(book.id, chapters[chapter], index: chapter, of: chapters.count, fraction: f, line: book.root == nil ? line ?? 0 : nil)
    }
}

struct ReaderIcon: View {
    var name: String
    var label: String
    var run: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: run) { Image(systemName: name).font(.system(size: 17)).frame(minWidth: 36, maxWidth: 44, minHeight: 44).opacity(enabled ? 1 : 0.35).contentShape(.rect) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// Title, close button and scrolling content of a reader's panel.
struct ReaderPanel<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                ReaderIcon(name: "xmark", label: "Close") { dismiss() }
            }
            .padding(.leading, 20).padding(.trailing, 10).padding(.top, 10)
            ScrollView { content.padding(.horizontal, 20).padding(.vertical, 12) }.scrollDismissesKeyboard(.immediately)
        }
        .foregroundStyle(Theme.ink)
    }
}

private struct ChapterPanel: View {
    var chapters: [BookChapter]
    var current: Int
    var open: (Int) -> Void
    @State private var volume = ""
    private var volumes: [String] {
        var seen: [String] = []
        for c in chapters { if let v = c.volume, !v.isEmpty, seen.last != v, !seen.contains(v) { seen.append(v) } }
        return seen
    }
    var body: some View {
        ScrollViewReader { r in
            ReaderPanel(title: "Chapters") {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("\(chapters.count) chapters").foregroundStyle(Theme.muted)
                        Spacer()
                        Text("\(current + 1) / \(chapters.count)").monospacedDigit().foregroundStyle(Theme.muted)
                    }
                    .font(.footnote).padding(.bottom, 8)
                    let volumes = volumes
                    if volumes.count > 1 { ChoiceMenu(title: "Volume", options: [("", "All")] + volumes.map { ($0, $0) }, value: $volume).padding(.bottom, 8) }
                    ForEach(Array(chapters.enumerated()).filter { volume.isEmpty || $0.element.volume == volume }, id: \.offset) { i, c in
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

private struct SearchPanel: View {
    var paragraphs: [String]
    var open: (Int) -> Void
    @State private var query = ""
    @FocusState private var typing: Bool
    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let hits = q.count < 2 ? [] : paragraphs.enumerated().filter { $0.element.localizedStandardContains(q) }.prefix(200)
        ReaderPanel(title: "Search chapter") {
            LazyVStack(alignment: .leading, spacing: 10) {
                SearchLine(prompt: "Find in this chapter", text: $query).focused($typing)
                if q.count > 1 { Text(hits.isEmpty ? "No matches in this chapter." : "\(hits.count) passages").font(.footnote).foregroundStyle(Theme.muted) }
                ForEach(Array(hits), id: \.offset) { i, p in
                    Button { open(i) } label: { Text(Self.excerpt(p, q)).font(.subheadline).lineLimit(3).multilineTextAlignment(.leading).panelRow() }.buttonStyle(.plain)
                }
            }
        }
        .onAppear { typing = true }
    }
    /// The words around the match, with the match in the accent colour.
    static func excerpt(_ p: String, _ q: String) -> AttributedString {
        guard let r = p.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return AttributedString(p) }
        let from = p.index(r.lowerBound, offsetBy: -50, limitedBy: p.startIndex) ?? p.startIndex
        var hit = AttributedString(String(p[r]))
        hit.foregroundColor = Theme.accent
        return AttributedString((from > p.startIndex ? "…" : "") + p[from..<r.lowerBound]) + hit + AttributedString(String(p[r.upperBound...]))
    }
}

private struct BookmarkPanel: View {
    @State var showsNotes: Bool
    var marks: [BookMark]
    var notes: [BookNote]
    var open: (BookMark) -> Void
    var read: (BookNote) -> Void
    var edit: (BookNote) -> Void
    var remove: (BookNote) -> Void
    var body: some View {
        ReaderPanel(title: showsNotes ? "Highlights and notes" : "Bookmarks") {
            LazyVStack(alignment: .leading, spacing: 10) {
                OptionRow(options: [(false, "Bookmarks"), (true, "Highlights")], value: $showsNotes).padding(.bottom, 6)
                if showsNotes {
                    if notes.isEmpty { EmptyNote(text: "Hold a word in the text, mark a passage and choose Highlight or Add note.") }
                    ForEach(notes) { n in row(n) }
                } else {
                    if marks.isEmpty { EmptyNote(text: "Bookmark a passage with the button at the bottom of the page.") }
                    ForEach(marks) { m in row(m) }
                }
            }
        }
    }
    private func row(_ m: BookMark) -> some View {
        HStack(spacing: 8) {
            Button { open(m) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.chapterTitle).font(.caption.weight(.semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                    Text(m.preview).font(.subheadline).lineLimit(3)
                    Text(Date(timeIntervalSince1970: m.createdAt / 1000), format: .dateTime.day().month().year()).font(.caption2).foregroundStyle(Theme.subtle)
                }
                .multilineTextAlignment(.leading).panelRow()
            }
            .buttonStyle(.plain)
            ReaderIcon(name: "trash", label: "Remove bookmark") { BookShelf.shared.unmark(m) }.foregroundStyle(Theme.subtle)
        }
    }
    private func row(_ n: BookNote) -> some View {
        HStack(spacing: 4) {
            Button { read(n) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Capsule().fill(Color(hex: n.color)).frame(width: 4)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(n.chapterLabel ?? "").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                        if !n.title.isEmpty { Text(n.title).font(.subheadline.weight(.semibold)).lineLimit(1) }
                        Text(n.text).font(.subheadline).lineLimit(3)
                        if !n.body.isEmpty { Text(n.body).font(.footnote).foregroundStyle(Theme.muted).lineLimit(3) }
                        if !n.tags.isEmpty { Text(n.tags.map { "#" + $0 }.joined(separator: " ")).font(.caption2).foregroundStyle(Theme.subtle).lineLimit(1) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading).panelRow()
            }
            .buttonStyle(.plain)
            VStack(spacing: 0) {
                ReaderIcon(name: "square.and.pencil", label: "Edit note") { edit(n) }
                ReaderIcon(name: "trash", label: "Remove highlight") { remove(n) }
            }
            .foregroundStyle(Theme.subtle)
        }
    }
}

/// The desktop's editor for a highlight.
private struct NoteEditor: View {
    @State var note: BookNote
    var book: String
    var title: String
    @State private var tags = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(note.text).font(.system(.body, design: .serif)).lineLimit(8)
                        .padding(.horizontal, 6).padding(.vertical, 3).background(Color(hex: note.color).opacity(note.density / 100), in: .rect(cornerRadius: 4))
                        .padding(.leading, 12).overlay(alignment: .leading) { Capsule().fill(Color(hex: note.color)).frame(width: 3) }
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Title (optional)", text: $note.title).font(.title3.weight(.medium))
                        Divider()
                        TextField("Write your note here", text: $note.body, axis: .vertical).lineLimit(5...14)
                    }
                    .padding(14).background(Theme.elevated.opacity(0.6), in: .rect(cornerRadius: Theme.radius(14)))
                    SettingGroup(title: "Ink color") {
                        Wrap(spacing: 8) {
                            ForEach(BookNote.inks, id: \.self) { c in
                                Button { note.color = c } label: { Circle().fill(Color(hex: c)).frame(width: 32, height: 32).padding(4).overlay { Circle().stroke(note.color == c ? Theme.ink : .clear, lineWidth: 2) } }
                                    .buttonStyle(.plain).accessibilityLabel("Color \(c)").accessibilityAddTraits(note.color == c ? .isSelected : [])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    RangeRow(title: "Ink density", symbol: "highlighter", value: $note.density, range: 20...90, step: 5, show: { "\(Int($0))%" })
                    SettingGroup(title: "Tags") {
                        TextField("study, character, quote", text: $tags).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(12).background(Theme.elevated.opacity(0.6), in: .rect(cornerRadius: Theme.radius(12)))
                    }
                    SwitchRow(title: "Reference", note: "Marks every place in the book with these words.", isOn: $note.reference)
                    Button("Delete highlight", systemImage: "trash", role: .destructive) { BookNotes.shared.remove(note, from: book); dismiss() }.frame(minHeight: 44)
                    Text(title).font(.caption).foregroundStyle(Theme.subtle)
                }
                .padding(20).frame(maxWidth: 640).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively).foregroundStyle(Theme.ink)
            .navigationTitle(note.reference ? "Reference" : "Annotation").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        note.tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        BookNotes.shared.put(note, in: book)
                        dismiss()
                    }
                }
            }
        }
        .tint(Theme.accent)
        .onAppear { tags = note.tags.joined(separator: ", ") }
    }
}

private extension View {
    func panelRow() -> some View {
        padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.elevated.opacity(0.6), in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.edge) }.contentShape(.rect)
    }
}

// MARK: Settings

/// The desktop's "Reading settings", in its order.
struct BookSettings: View {
    @State private var prefs = ReaderPrefs.shared
    @State private var cleared = false
    @State private var importing = false
    @State private var fontError: String?
    @AppStorage("reader.adjustments") private var adjusting = true
    var body: some View {
        ReaderPanel(title: "Reading settings") {
            VStack(alignment: .leading, spacing: 26) {
                SettingGroup(title: "Reading mode") {
                    HStack(spacing: 10) {
                        OptionCard(title: "Harbor", icon: "layout-long", isOn: prefs.book.mode == .harbor) { prefs.book.mode = .harbor }
                        OptionCard(title: "Book", icon: "layout-book", isOn: prefs.book.mode == .book) { prefs.book.mode = .book }
                    }
                }
                SettingGroup(title: "Saved audio") {
                    Button { EdgeSpeech.clear(); cleared = true } label: {
                        Label(cleared ? "Saved audio deleted" : "Delete saved audio", systemImage: cleared ? "checkmark" : "trash").font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 46)
                            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.edge) }.contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(cleared)
                }
                SettingGroup(title: "Paper") {
                    HStack(spacing: 10) {
                        ForEach(BookPrefs.Paper.allCases, id: \.self) { p in
                            let on = prefs.book.background == p
                            Button { prefs.book.background = p } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: p == .dark ? "moon" : p == .dim ? "moon.haze" : "sun.max").font(.title3)
                                    Text(p.name).font(.caption.weight(.medium))
                                }
                                .foregroundStyle(Color(hex: p.colors.ink)).frame(maxWidth: .infinity, minHeight: 64).background(Color(hex: p.colors.page), in: .rect(cornerRadius: 12))
                                .overlay { RoundedRectangle(cornerRadius: 12).stroke(on ? Theme.accent : Theme.edge, lineWidth: on ? 2 : 1) }
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                type
                DisclosureGroup(isExpanded: $adjusting) {
                    VStack(spacing: 16) {
                        RangeRow(title: "Text size", value: $prefs.book.fontSize, range: 15...34, show: { "\(Int($0)) px" })
                        RangeRow(title: "Line height", value: $prefs.book.lineHeight, range: 1.25...2.4, step: 0.05, show: { $0.formatted(.number.precision(.fractionLength(2))) })
                        RangeRow(title: "Page width", value: $prefs.book.width, range: 520...1080, step: 20, show: { "\(Int($0)) px" })
                        RangeRow(title: "Brightness", value: $prefs.book.brightness, range: 55...120, show: { "\(Int($0))%" })
                    }
                    .padding(.top, 12)
                } label: { Text("Reading adjustments").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink) }
                .tint(Theme.muted)
                SettingGroup(title: "Direction") {
                    OptionRow(options: [(.auto, "Auto"), (.ltr, "LTR"), (.rtl, "RTL")], value: $prefs.book.direction)
                }
                SwitchRow(title: "Focus mode", note: "Hides the controls while you read. Tap the page to bring them back.", isOn: $prefs.book.focusMode)
                tracker
            }
            .padding(.bottom, 20)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font]) {
            guard case .success(let u) = $0 else { return }
            do { try prefs.addFont(u); fontError = nil } catch { fontError = error.localizedDescription }
        }
    }
    private var type: some View {
        SettingGroup(title: "Type") {
            OptionRow<BookPrefs.Face?>(options: BookPrefs.Face.allCases.map { ($0, $0.rawValue.capitalized) }, value: Binding { prefs.book.customFont == nil ? prefs.book.font : nil } set: {
                if let f = $0 { prefs.book.font = f; prefs.book.customFont = nil }
            }, font: { .custom($0 == .arabic ? "Geeza Pro" : $0 == .classic ? "Palatino" : "Georgia", size: 16) })
            ForEach(prefs.fonts, id: \.self) { f in
                HStack {
                    Button { prefs.book.customFont = f } label: {
                        HStack { Text((f as NSString).deletingPathExtension).lineLimit(1); Spacer(); if prefs.book.customFont == f { Image(systemName: "checkmark").foregroundStyle(Theme.accent) } }
                            .font(.subheadline).frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    ReaderIcon(name: "trash", label: "Remove font") { prefs.removeFont(f) }.foregroundStyle(Theme.subtle)
                }
            }
            Button("Import font", systemImage: "plus") { importing = true }.font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent).frame(minHeight: 44)
            if let fontError { Text(fontError).font(.caption).foregroundStyle(Theme.accent) }
        }
    }
    private var tracker: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwitchRow(title: "Line tracker", note: "Tap a paragraph to mark it, and again to clear it.", isOn: $prefs.book.lineTrack)
            Text("Tracker color").font(.caption).foregroundStyle(Theme.muted)
            Wrap(spacing: 10) {
                ForEach(BookPrefs.trackerColors, id: \.self) { c in
                    Button { prefs.book.lineTrackColor = c } label: {
                        Circle().fill(Color(hex: c)).frame(width: 30, height: 30).padding(4).overlay { Circle().stroke(prefs.book.lineTrackColor == c ? Theme.ink : .clear, lineWidth: 2) }
                    }
                    .buttonStyle(.plain).accessibilityLabel("Color \(c)")
                }
                ColorPicker("Custom color", selection: Binding { Color(hex: prefs.book.lineTrackColor) } set: { prefs.book.lineTrackColor = $0.hex }, supportsOpacity: false).labelsHidden().frame(width: 38, height: 38)
            }
            Text("Also marks the paragraph that is read aloud.").font(.caption).foregroundStyle(Theme.subtle)
        }
        .padding(14).background(Theme.elevated.opacity(0.4), in: .rect(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.edge) }
    }
}

// MARK: Voices

/// Plays one sentence of a voice.
@MainActor @Observable
final class VoiceSample {
    private(set) var loading: String?
    private(set) var error: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?
    func play(_ v: EdgeVoice) {
        stop()
        Narrator.shared.pause()
        loading = v.id
        error = nil
        let text = v.language == "ar" ? "مرحبًا بك في هاربر. يساعدك هذا المقطع القصير على مقارنة الصوت والنبرة ووضوح القراءة."
            : "Welcome to Harbor. This short sample helps you compare the voice, tone, and reading clarity."
        task = Task {
            do {
                let c = try await EdgeSpeech.shared.clip([text], voice: v.id)
                guard !Task.isCancelled else { return }
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try AVAudioSession.sharedInstance().setActive(true)
                player = try AVAudioPlayer(contentsOf: c.file)
                player?.enableRate = true
                player?.rate = Float(Narrator.shared.speed)
                player?.play()
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { loading = nil }
        }
    }
    func stop() { task?.cancel(); player?.stop(); player = nil; loading = nil }
}

struct VoicePanel: View {
    @State private var narrator = Narrator.shared
    @State private var sample = VoiceSample()
    @State private var chosen = Narrator.shared.voiceId
    /// The voice at the top; the list does not move when another one is chosen.
    @State private var first = Narrator.shared.voiceId
    @State private var language = Narrator.shared.language.split(separator: "-").first.map(String.init) ?? "en"
    @State private var query = ""
    private var languages: [(value: String, label: String)] {
        Set(narrator.voices.map(\.language)).map { ($0, Locale.current.localizedString(forLanguageCode: $0) ?? $0) }.sorted { $0.1 < $1.1 }
    }
    private var shown: [EdgeVoice] {
        let q = query.trimmingCharacters(in: .whitespaces)
        // The chosen voice, then those the desktop recommends, then the rest.
        let known = EdgeVoice.standard.map(\.id)
        func rank(_ v: EdgeVoice) -> Int { v.id == first ? -1 : known.firstIndex(of: v.id) ?? known.count }
        return narrator.voices.filter { q.isEmpty ? $0.language == language : ($0.name + " " + $0.id + " " + place($0)).localizedCaseInsensitiveContains(q) }
            .enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
    private func place(_ v: EdgeVoice) -> String { Locale.current.localizedString(forIdentifier: v.locale) ?? v.locale }
    var body: some View {
        ReaderPanel(title: "Narration voice") {
            LazyVStack(alignment: .leading, spacing: 12) {
                RangeRow(title: "Speed", symbol: "gauge.with.dots.needle.50percent", value: $narrator.speed, range: 0.5...2, step: 0.05, show: { $0.formatted(.number.precision(.fractionLength(2))) + "×" })
                SearchLine(prompt: "Search voices", text: $query)
                if query.isEmpty { ChoiceMenu(title: "Language", options: languages, value: $language) }
                if let e = sample.error { Text(e).font(.footnote).foregroundStyle(Theme.accent) }
                ForEach(shown) { v in
                    HStack(spacing: 6) {
                        Button { chosen = v.id; narrator.choose(v) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.name).font(.subheadline.weight(.semibold))
                                    Text("\(place(v)) · \(v.gender)").font(.caption).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                if v.id == chosen { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                            .panelRow()
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(v.id == chosen ? .isSelected : [])
                        if sample.loading == v.id { ProgressView().frame(width: 44, height: 44) }
                        else { ReaderIcon(name: "speaker.wave.2", label: "Hear \(v.name)") { sample.play(v) } }
                    }
                }
                Text("These are the Microsoft Edge voices Harbor uses on the desktop. They need internet: the text of the pages you listen to is sent to Microsoft, which returns the sound. Without internet the voice of your iPhone or iPad reads instead.")
                    .font(.caption).foregroundStyle(Theme.subtle).padding(.top, 6)
            }
        }
        .task { await narrator.loadVoices() }
        .onDisappear { sample.stop() }
    }
}

/// Keeps the narration in reach while the user is elsewhere in the app.
struct NarratorBar: View {
    @State private var narrator = Narrator.shared
    var body: some View {
        if narrator.isActive, let book = narrator.book {
            HStack(spacing: 12) {
                Image(systemName: "headphones").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(book.title).font(.subheadline.weight(.semibold))
                    if narrator.chapters.indices.contains(narrator.chapter) { Text(narrator.chapters[narrator.chapter].title).font(.caption).foregroundStyle(Theme.muted) }
                }
                .lineLimit(1)
                Spacer()
                Button(narrator.phase == .speaking ? "Pause" : "Play", systemImage: narrator.phase == .speaking ? "pause.fill" : "play.fill") { narrator.toggle() }
                Button("Stop", systemImage: "xmark") { narrator.stop() }
            }
            .labelStyle(BarLabels()).padding(.horizontal).frame(minHeight: 56).background(Theme.elevated)
        }
    }
    private struct BarLabels: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.icon.frame(width: 44, height: 44).contentShape(.rect) }
    }
}

// MARK: The page

/// Lets the bars ask the page something.
@MainActor
final class PageRemote {
    fileprivate weak var web: WKWebView?
    fileprivate weak var page: BookPage.Coordinator?
    /// The first paragraph in view.
    func top() async -> (String, Int)? {
        guard let page, page.ready, let r = try? await web?.evaluateJavaScript("harbor.top(\(page.page.top),\(page.page.size.width))") else { return nil }
        return BookPage.Coordinator.hit(r)
    }
    func show(_ k: PassageKey) { if let web { page?.show(web, k, animated: true) } }
    /// False at either end of the chapter.
    func turn(_ by: Int) -> Bool { web.map { page?.turn($0, by) ?? false } ?? false }
}

/// Marked words: a paragraph of the page, and the part of it.
struct PagePick: Equatable {
    var text: String
    var turn: Int
    var start: Int
    var end: Int
    static func read(_ r: Any?) -> [PagePick] {
        (r as? [[Any]] ?? []).compactMap { a in
            guard a.count == 4, let t = a[0] as? String else { return nil }
            let n = a[1...].compactMap { ($0 as? NSNumber)?.intValue }
            return n.count == 3 ? PagePick(text: t, turn: n[0], start: n[1], end: n[2]) : nil
        }
    }
}

/// Adds the two actions to the menu that appears over marked words.
private final class PageWebView: WKWebView {
    var pick: ((Bool) -> Void)?
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        let mark = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in self?.pick?(false) }
        let write = UIAction(title: "Add note", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in self?.pick?(true) }
        builder.insertSibling(UIMenu(options: .displayInline, children: [mark, write]), beforeMenu: .standardEdit)
    }
}

/// One chapter. The book's own scripts never run, and it cannot open web pages inside the reader.
struct BookPage: UIViewRepresentable {
    var content: BookContent
    var root: URL?
    var prefs: BookPrefs
    var isRightToLeft: Bool
    var size: CGSize
    /// Room for the bars.
    var top: CGFloat
    var bottom: CGFloat
    var start: Double
    var startAt: PassageKey?
    /// Read aloud, or marked by the line tracker.
    var marked: PassageKey?
    var painted: [PaintedPassage] = []
    var remote: PageRemote
    var moved: (Double) -> Void
    var tapped: ((text: String, turn: Int)?, Double) -> Void
    var jump: (URL) -> Bool
    /// Marked words, and whether a note is to be written about them.
    var picked: ([PagePick], Bool) -> Void = { _, _ in }
    var noteTapped: (String) -> Void = { _ in }

    static let script = """
    window.harbor=(function(){
    var sel='p,h1,h2,h3,h4,h5,h6,li,blockquote,dt,dd,td,figcaption,pre,div,section,article',memo=null;
    var n=function(s){return s.replace(/\\u00ad/g,'').replace(/\\s+/g,' ').trim()};
    var all=function(){if(!memo){memo=[];var q=document.querySelectorAll(sel),seen={};for(var i=0;i<q.length;i++){if(q[i].querySelector(sel))continue;
    var t=n(q[i].textContent);if(!t)continue;var k='_'+t;seen[k]=(seen[k]||0)+1;memo.push({e:q[i],t:t,k:seen[k]-1})}}return memo};
    var find=function(t,k){var a=all(),last=null;for(var i=0;i<a.length;i++)if(a[i].t===t){last=a[i];if(a[i].k===k)return last.e}
    if(last)return last.e;for(i=0;i<a.length;i++)if(a[i].t.indexOf(t)>=0||(a[i].t.length>20&&t.indexOf(a[i].t)>=0))return a[i].e;return null};
    var held=[];
    // The place in the page of every letter of the paragraph's plain text.
    var map=function(e){var w=document.createTreeWalker(e,4),p=[],gap=true,x;while(x=w.nextNode()){var d=x.data;for(var i=0;i<d.length;i++){if(d[i]==='\\u00ad')continue;
    if(/\\s/.test(d[i])){if(!gap){p.push([x,i]);gap=true}}else{p.push([x,i]);gap=false}}}if(gap&&p.length)p.pop();return p};
    var give=function(x){return x?[x.t,x.k]:null};
    return{find:find,
    pick:function(){var s=getSelection();if(!s||s.isCollapsed||!s.rangeCount)return null;var r=s.getRangeAt(0),o=[],a=all();
    for(var i=0;i<a.length;i++){if(!r.intersectsNode(a[i].e))continue;var p=map(a[i].e),b=-1,z=-1;
    for(var j=0;j<p.length;j++)if(r.comparePoint(p[j][0],p[j][1])===0&&r.comparePoint(p[j][0],p[j][1]+1)===0){if(b<0)b=j;z=j+1}
    if(b>=0)o.push([a[i].t,a[i].k,b,z])}s.removeAllRanges();return o.length?o:null},
    paint:function(l){held=[];if(!window.CSS||!CSS.highlights)return -1;CSS.highlights.clear();for(var i=0;i<l.length;i++){var e=find(l[i][1],l[i][2]);if(!e)continue;
    var p=map(e),base=Math.max(0,n(e.textContent).indexOf(l[i][1])),b=base+l[i][3],z=Math.min(base+l[i][4],p.length);if(b>=z)continue;
    var r=document.createRange();r.setStart(p[b][0],p[b][1]);r.setEnd(p[z-1][0],p[z-1][1]+1);held.push([l[i][0],r]);
    var h=CSS.highlights.get(l[i][5]);if(h)h.add(r);else CSS.highlights.set(l[i][5],new Highlight(r))}return held.length},
    note:function(x,y){for(var i=held.length-1;i>=0;i--){var q=held[i][1].getClientRects();for(var j=0;j<q.length;j++)if(x>=q[j].left&&x<=q[j].right&&y>=q[j].top&&y<=q[j].bottom)return held[i][0]}return null},
    top:function(y,w){var a=all();for(var i=0;i<a.length;i++){var r=a[i].e.getBoundingClientRect();if(r.bottom>y+4&&r.right>0&&r.left<w&&r.height>0)return give(a[i])}return null},
    at:function(x,y){var e=document.elementFromPoint(x,y);if(!e)return null;if(e.closest('a[href]'))return 'link';var a=all();for(var i=0;i<a.length;i++)if(a[i].e.contains(e))return give(a[i]);return null},
    mark:function(t,k){var o=document.querySelector('.harbor-now');if(o)o.classList.remove('harbor-now');if(t===null)return null;var h=find(t,k);if(h)h.classList.add('harbor-now');return this.box(t,k)},
    box:function(t,k){var h=find(t,k);if(!h)return null;var r=h.getClientRects()[0]||h.getBoundingClientRect(),b=h.getBoundingClientRect();return[r.left,b.top,b.bottom,b.height]}}})()
    """

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var page: BookPage
        var ready = false
        private var place: Double
        private var font: String?
        init(_ p: BookPage) { page = p; place = p.start }
        private var isBook: Bool { page.prefs.mode == .book }

        func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
            w.evaluateJavaScript(BookPage.script) { _, _ in }
            style(w)
            settle(w) { [weak self] in
                guard let self else { return }
                self.ready = true
                UIView.animate(withDuration: 0.15) { w.alpha = 1 }
                if let k = self.page.startAt, self.page.marked == nil { self.show(w, k, animated: false) }
                self.mark(w)
                self.paint(w)
            }
        }
        func paint(_ w: WKWebView) {
            guard ready else { return }
            let kinds = Set(page.painted.map { Self.ink($0) })
            put(w, "harbor-notes", kinds.map { "::highlight(\($0.name)){background-color:\($0.css)}" }.sorted().joined())
            let list = page.painted.map { [$0.note, $0.key.text, $0.key.turn, $0.start, $0.end, Self.ink($0).name] as [Any] }
            guard let d = try? JSONSerialization.data(withJSONObject: list), let json = String(data: d, encoding: .utf8) else { return }
            w.evaluateJavaScript("harbor.paint(\(json))") { _, _ in }
        }
        private struct Ink: Hashable { var name: String; var css: String }
        private static func ink(_ p: PaintedPassage) -> Ink {
            let hex = p.color.dropFirst(), density = Int(min(100, max(0, p.density)))
            // The colour comes from the account and goes into the page's style.
            let safe = hex.count == 6 && hex.allSatisfy(\.isHexDigit) ? String(hex) : "f2c867", n = Int(safe, radix: 16) ?? 0
            return Ink(name: "hb-\(safe)-\(density)", css: "rgba(\(n >> 16 & 255),\(n >> 8 & 255),\(n & 255),\(Double(density) / 100))")
        }
        func pick(_ w: WKWebView, writes: Bool) {
            w.evaluateJavaScript("harbor.pick()") { [weak self] r, _ in
                let parts = PagePick.read(r)
                if !parts.isEmpty { self?.page.picked(parts, writes) }
            }
        }
        /// New sizes are laid out a moment after the style changed.
        private func settle(_ w: WKWebView, then: @escaping () -> Void = {}) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self, weak w] in
                guard let self, let w else { return }
                let s = w.scrollView
                if self.isBook {
                    // Columns end without the margin of the last page.
                    let over = s.contentSize.width.truncatingRemainder(dividingBy: self.page.size.width)
                    let missing = over > 1 ? self.page.size.width - over : 0
                    s.contentInset = self.page.isRightToLeft ? .init(top: 0, left: missing, bottom: 0, right: 0) : .init(top: 0, left: 0, bottom: 0, right: missing)
                }
                self.go(s, to: self.place, animated: false)
                then()
            }
        }
        func restyle(_ w: WKWebView) {
            guard ready else { return }
            style(w)
            settle(w) { [weak self] in self?.mark(w) }
        }
        private func style(_ w: WKWebView) {
            let p = page.prefs, c = p.background.colors, width = page.size.width
            w.scrollView.isPagingEnabled = isBook
            w.scrollView.alwaysBounceVertical = !isBook
            w.scrollView.contentInset = .zero
            w.scrollView.showsVerticalScrollIndicator = !isBook
            w.scrollView.showsHorizontalScrollIndicator = false
            let layout: String
            if isBook {
                // Two pages side by side where they fit, as in an open book.
                let pages: CGFloat = width > 900 ? 2 : 1
                let side = max(22, (width / pages - p.width) / 2), column = width / pages - side * 2
                layout = """
                html{background:\(c.page)!important;overflow:visible!important;height:auto!important}
                body{margin:0!important;max-width:none!important;width:auto!important;box-sizing:border-box!important;height:\(Int(page.size.height))px!important;padding:\(Int(page.top) + 14)px \(side)px \(Int(page.bottom))px!important;
                column-width:\(column)px!important;column-gap:\(side * 2)px!important;column-fill:auto!important}
                img,svg{max-height:\(Int(page.size.height - page.top - page.bottom))px!important}
                """
            } else {
                layout = """
                html{background:\(width > p.width + 40 ? c.desk : c.page)!important}
                body{margin:0 auto!important;box-sizing:border-box!important;max-width:\(p.width)px!important;min-height:100vh;padding:\(Int(page.top) + 14)px \(width > 700 ? 56 : 22)px \(Int(page.bottom) + 40)px!important}
                """
            }
            let family = (p.customFont == nil ? "" : "HarborFont,") + p.font.css
            let css = """
            html{-webkit-text-size-adjust:100%!important}\(layout)
            body{background:\(c.page)!important;color:\(c.ink)!important;direction:\(page.isRightToLeft ? "rtl" : "ltr")!important;font-size:\(p.fontSize)px!important;line-height:\(p.lineHeight)!important;font-family:\(family)!important;overflow-wrap:break-word}
            body *{color:inherit!important;background-color:transparent!important;font-family:inherit!important;line-height:inherit!important}
            p,li,dd,dt,blockquote,td,div,section{font-size:inherit!important}h1,h2,h3{line-height:1.3!important}
            img,svg{max-width:100%!important;height:auto!important}pre{white-space:pre-wrap}
            body .harbor-now{background-color:\(p.lineTrackColor)3d!important;box-shadow:0 0 0 5px \(p.lineTrackColor)3d;border-radius:3px;-webkit-box-decoration-break:clone}
            """
            put(w, "harbor-style", css)
            if font != p.customFont {
                font = p.customFont
                let data = p.customFont.flatMap { try? Data(contentsOf: ReaderPrefs.fontFolder.appending(path: $0)) }
                put(w, "harbor-font", data.map { "@font-face{font-family:HarborFont;src:url(data:font/ttf;base64,\($0.base64EncodedString()))}" } ?? "")
            }
        }
        private func put(_ w: WKWebView, _ id: String, _ css: String) {
            w.evaluateJavaScript("""
            (function(){var x='http://www.w3.org/1999/xhtml',s=document.getElementById('\(id)');if(!s){s=document.createElementNS(x,'style');s.id='\(id)';document.documentElement.appendChild(s)}s.textContent=\(SourceEngine.json(css));
            if(!document.querySelector('meta[name=viewport]')){var m=document.createElementNS(x,'meta');m.setAttribute('name','viewport');m.setAttribute('content','width=device-width,initial-scale=1');(document.head||document.documentElement).appendChild(m)}})()
            """) { _, _ in }
        }

        // MARK: Places

        /// Scrollable distance, and how far along it the page is.
        private func room(_ s: UIScrollView) -> CGFloat {
            isBook ? s.contentSize.width + s.contentInset.left + s.contentInset.right - s.bounds.width : s.contentSize.height - s.bounds.height
        }
        private func share(_ s: UIScrollView) -> Double {
            let r = room(s)
            guard r > 1 else { return 0 }
            let f = (isBook ? s.contentOffset.x + s.contentInset.left : s.contentOffset.y) / r
            return min(1, max(0, isBook && page.isRightToLeft ? 1 - f : f))
        }
        private func go(_ s: UIScrollView, to f: Double, animated: Bool) {
            let r = max(0, room(s))
            if isBook {
                let at = (r * (page.isRightToLeft ? 1 - f : f) / s.bounds.width).rounded() * s.bounds.width
                s.setContentOffset(CGPoint(x: min(r, at) - s.contentInset.left, y: 0), animated: animated)
            } else { s.setContentOffset(CGPoint(x: 0, y: r * f), animated: animated) }
        }
        func turn(_ w: WKWebView, _ by: Int) -> Bool {
            let s = w.scrollView, r = room(s), step = CGFloat(page.isRightToLeft ? -by : by) * s.bounds.width
            let at = s.contentOffset.x + s.contentInset.left + step
            guard ready, isBook, at > -2, at < r + 2 else { return false }
            s.setContentOffset(CGPoint(x: at - s.contentInset.left, y: 0), animated: true)
            return true
        }
        func show(_ w: WKWebView, _ k: PassageKey, animated: Bool) { look(w, "harbor.box", k, always: true, animated: animated) }
        /// Marks the paragraph and keeps it in view.
        func mark(_ w: WKWebView) {
            guard ready else { return }
            if let k = page.marked { look(w, "harbor.mark", k, always: false, animated: true) } else { w.evaluateJavaScript("harbor.mark(null,0)") { _, _ in } }
        }
        private func look(_ w: WKWebView, _ call: String, _ k: PassageKey, always: Bool, animated: Bool) {
            w.evaluateJavaScript("\(call)(\(SourceEngine.json(k.text)),\(k.turn))") { [weak self, weak w] r, _ in
                guard let self, let w, let b = (r as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), b.count == 4 else { return }
                let s = w.scrollView
                if self.isBook {
                    let by = (b[0] / s.bounds.width).rounded(.down)
                    guard by != 0 else { return }
                    let x = s.contentOffset.x + by * s.bounds.width
                    s.setContentOffset(CGPoint(x: min(max(x, -s.contentInset.left), self.room(s) - s.contentInset.left), y: 0), animated: animated)
                } else if always || b[1] < self.page.top || b[2] > s.bounds.height * 0.75 {
                    let y = s.contentOffset.y + b[1] - self.page.top - (always ? 14 : s.bounds.height * 0.15)
                    s.setContentOffset(CGPoint(x: 0, y: min(max(0, y), max(0, self.room(s)))), animated: animated)
                }
            }
        }
        static func hit(_ r: Any?) -> (String, Int)? {
            guard let a = r as? [Any], a.count == 2, let t = a[0] as? String, let k = (a[1] as? NSNumber)?.intValue else { return nil }
            return (t, k)
        }

        // MARK: Touch

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard ready, let w = g.view as? WKWebView else { return }
            let p = g.location(in: w)
            w.evaluateJavaScript("[harbor.note(\(p.x),\(p.y)),harbor.at(\(p.x),\(p.y))]") { [weak self] both, _ in
                guard let self, let both = both as? [Any], both.count == 2 else { return }
                if let id = both[0] as? String { return self.page.noteTapped(id) }
                let r = both[1]
                guard r as? String != "link" else { return }
                self.page.tapped(Self.hit(r).map { (text: $0.0, turn: $0.1) }, p.x / max(1, w.bounds.width))
            }
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
        func scrollViewDidEndDecelerating(_ s: UIScrollView) { report(s) }
        func scrollViewDidEndScrollingAnimation(_ s: UIScrollView) { report(s) }
        func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate d: Bool) { if !d { report(s) } }
        private func report(_ s: UIScrollView) {
            guard ready else { return }
            place = share(s)
            page.moved(place)
        }

        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let u = a.request.url else { return decisionHandler(.cancel) }
            if a.navigationType == .linkActivated {
                if !u.isFileURL { UIApplication.shared.open(u); return decisionHandler(.cancel) }
                if page.jump(u) { return decisionHandler(.cancel) }
                // Only a mark in the open chapter is left; other files are not for reading.
                if case .page(let file) = page.content, u.lastPathComponent != file.lastPathComponent { return decisionHandler(.cancel) }
            }
            decisionHandler(u.isFileURL || u.scheme == "about" ? .allow : .cancel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.defaultWebpagePreferences.preferredContentMode = .mobile
        c.websiteDataStore = .nonPersistent()
        let w = PageWebView(frame: CGRect(origin: .zero, size: size), configuration: c)
        w.pick = { [weak w, weak page = context.coordinator] writes in if let w { page?.pick(w, writes: writes) } }
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.backgroundColor = .clear
        w.scrollView.contentInsetAdjustmentBehavior = .never
        w.alpha = 0
        w.navigationDelegate = context.coordinator
        w.scrollView.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
        tap.delegate = context.coordinator
        w.addGestureRecognizer(tap)
        remote.web = w
        remote.page = context.coordinator
        switch content {
        case .page(let file): w.loadFileURL(file, allowingReadAccessTo: root ?? file.deletingLastPathComponent())
        case .text(let paragraphs, let images):
            func safe(_ s: String) -> String {
                s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
            }
            let body = paragraphs.map { "<p>\(safe($0))</p>" }.joined() + images.map { "<img src=\"\(safe($0.absoluteString))\">" }.joined()
            w.loadHTMLString("<!doctype html><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><body>\(body)", baseURL: nil)
        }
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {
        let old = context.coordinator.page
        context.coordinator.page = self
        if old.prefs != prefs || old.size != size || old.isRightToLeft != isRightToLeft { context.coordinator.restyle(w) }
        else if old.marked != marked { context.coordinator.mark(w) }
        if old.painted != painted { context.coordinator.paint(w) }
    }
}
