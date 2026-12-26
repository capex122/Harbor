import CoreGraphics
import Foundation
import Observation

/// Settings of the eBook reader, with the names, choices and defaults of the desktop (src/lib/ebook/reader-state.ts).
struct BookPrefs: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable { case harbor, book }
    enum Paper: String, Codable, CaseIterable {
        case dark, dim, light
        var name: String { rawValue.capitalized }
        /// Around the page, the page, its text, and quieter text.
        var colors: (desk: String, page: String, ink: String, muted: String) {
            switch self {
            case .dark: ("#090a0c", "#17181b", "#e9e3d8", "#8f8b84")
            case .dim: ("#17130f", "#2d261e", "#eadbc5", "#aa9a86")
            case .light: ("#c8c0b3", "#f4eddf", "#29251f", "#776f64")
            }
        }
    }
    enum Face: String, Codable, CaseIterable {
        case literary, arabic, classic
        /// The desktop's fonts, and the ones iOS has in their place.
        var css: String {
            switch self {
            case .literary: "Georgia,'Times New Roman',serif"
            case .arabic: "'Traditional Arabic','Noto Naskh Arabic','Geeza Pro','Al Nile',serif"
            case .classic: "'Book Antiqua',Palatino,serif"
            }
        }
    }
    enum Direction: String, Codable, CaseIterable { case auto, ltr, rtl }
    var mode = Mode.harbor
    var background = Paper.dark
    var font = Face.literary
    /// File name of a font the user brought.
    var customFont: String?
    var fontSize = 19.0
    var lineHeight = 1.85
    var width = 768.0
    var brightness = 100.0
    var direction = Direction.auto
    var focusMode = false
    var lineTrack = false
    var lineTrackColor = "#ff9f4d"

    static let trackerColors = ["#ff9f4d", "#f2c867", "#e89991", "#d184a5", "#bba4d9", "#60a5fa", "#8fc9c2", "#b4cfa2"]
}

/// Settings of the manga reader (src/views/manga/manga-reader/reader-prefs.ts).
struct MangaPrefs: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        case long, horizontal = "long-h", paged, double, book
        var name: String { switch self { case .long: "Long strip"; case .horizontal: "Horizontal"; case .paged: "Single"; case .double: "Double"; case .book: "Book" } }
        var icon: String { switch self { case .long, .horizontal: "layout-long"; case .paged: "layout-single"; case .double: "layout-double"; case .book: "layout-book" } }
        var isStrip: Bool { self == .long || self == .horizontal }
        var isSpread: Bool { self == .double || self == .book }
    }
    enum Fit: String, Codable { case width, height, original }
    enum Background: String, Codable, CaseIterable {
        case dark, gray, light
        var name: String { switch self { case .dark: "Dark"; case .gray: "Dim"; case .light: "Light" } }
        var hex: String { switch self { case .dark: "#0b0b0d"; case .gray: "#262626"; case .light: "#f5f5f5" } }
    }
    enum Arrows: String, Codable, CaseIterable {
        case right = "stack-br", left = "stack-bl", bottom, sides
        var name: String { switch self { case .right: "Bottom right"; case .left: "Bottom left"; case .bottom: "Bottom center"; case .sides: "Sides" } }
    }
    var mode = Mode.long
    var fit = Fit.width
    var bg = Background.dark
    var zoom = 1.0
    var rtl = true
    var autoNextChapter = true
    var navPos = Arrows.right
    var doubleGap = 0.0
    var smartSpreads = true
    var singleCover = false
    var focusMode = false
    var cropBorders = false
    var privateReading = false
    var hideChapterEndHint = false
}

/// src/lib/manga/night-reading.ts
struct NightReading: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable { case off, on, scheduled }
    var mode = Mode.off
    var brightness = 65.0
    var warmth = 0.0
    var inverted = false
    /// Minutes since midnight.
    var start = 21 * 60
    var end = 7 * 60

    /// A schedule may span midnight. Equal times mean no period at all.
    func isActive(at now: Date, calendar: Calendar = .current) -> Bool {
        guard mode == .scheduled else { return mode == .on }
        let c = calendar.dateComponents([.hour, .minute], from: now), t = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return start < end ? t >= start && t < end : start > end && (t >= start || t < end)
    }
}

@MainActor @Observable
final class ReaderPrefs {
    static let shared = ReaderPrefs()
    var book: BookPrefs { didSet { Self.save(book, "reader.book") } }
    var manga: MangaPrefs { didSet { Self.save(manga, "reader.manga") } }
    var night: NightReading { didSet { Self.save(night, "reader.night") } }
    private(set) var fonts: [String] = []

    init() {
        book = Self.load("reader.book") ?? BookPrefs()
        manga = Self.load("reader.manga") ?? MangaPrefs()
        night = Self.load("reader.night") ?? NightReading()
        listFonts()
    }
    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func save<T: Encodable>(_ v: T, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key) }

    // MARK: Fonts the user brought

    struct FontError: LocalizedError { var errorDescription: String? }
    nonisolated static var fontFolder: URL { Files.support.appending(path: "Fonts") }
    private func listFonts() {
        fonts = ((try? FileManager.default.contentsOfDirectory(atPath: Self.fontFolder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }
    func addFont(_ file: URL) throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let d = try Data(contentsOf: file)
        guard d.count < 16 << 20 else { throw FontError(errorDescription: "That font is over 16 MB. Try a lighter file.") }
        guard CGDataProvider(data: d as CFData).flatMap(CGFont.init) != nil else { throw FontError(errorDescription: "That file is not a valid font.") }
        try FileManager.default.createDirectory(at: Self.fontFolder, withIntermediateDirectories: true)
        try d.write(to: Self.fontFolder.appending(path: file.lastPathComponent), options: .atomic)
        listFonts()
        book.customFont = file.lastPathComponent
    }
    func removeFont(_ name: String) {
        try? FileManager.default.removeItem(at: Self.fontFolder.appending(path: name))
        if book.customFont == name { book.customFont = nil }
        listFonts()
    }
}
