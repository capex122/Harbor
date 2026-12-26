import Foundation

enum Lang {
    // ISO 639-2 bibliographic codes and OpenSubtitles' own codes, which Foundation does not map.
    private static let odd = ["ger": "de", "fre": "fr", "dut": "nl", "gre": "el", "chi": "zh", "zht": "zh", "zhe": "zh",
                              "cze": "cs", "rum": "ro", "per": "fa", "ice": "is", "may": "ms", "slo": "sk", "alb": "sq",
                              "arm": "hy", "baq": "eu", "bur": "my", "geo": "ka", "mac": "mk", "wel": "cy", "pob": "pt",
                              "pb": "pt", "scc": "sr", "scr": "hr", "spn": "es", "spl": "es", "ea": "es"]

    /// Two-letter code for anything an addon or a file may call a language.
    static func code(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let l = raw.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? raw
        if let m = odd[l] { return m }
        if l.count == 2 { return l }
        if l.count == 3 { return Locale.LanguageCode(l).identifier(.alpha2) ?? l }
        return names[l] ?? l
    }
    private static let names: [String: String] = Dictionary(
        common.compactMap { c in Locale(identifier: "en").localizedString(forLanguageCode: c).map { ($0.lowercased(), c) } },
        uniquingKeysWith: { a, _ in a })

    static let common = ["ar", "bg", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fr", "he", "hi", "hr", "hu", "id",
                         "it", "ja", "ko", "ms", "nl", "no", "pl", "pt", "ro", "ru", "sk", "sr", "sv", "th", "tr", "uk",
                         "ur", "vi", "zh"]

    static func name(_ raw: String?) -> String {
        guard let c = code(raw), c != "und" else { return "Unknown" }
        return Locale.current.localizedString(forLanguageCode: c) ?? c.uppercased()
    }
}
