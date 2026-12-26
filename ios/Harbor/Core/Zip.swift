import Compression
import Foundation

enum Inflate {
    /// Raw deflate, the format inside zip and gzip.
    static func raw(_ input: Data, expected: Int? = nil, limit: Int = 512 << 20) throws -> Data {
        var out = Data()
        if let expected { out.reserveCapacity(min(expected, limit)) }
        let f = try OutputFilter(.decompress, using: .zlib, bufferCapacity: 65_536) { chunk in
            guard let chunk else { return }
            guard out.count + chunk.count <= limit else { throw ZipError.tooLarge }
            out.append(chunk)
        }
        try f.write(input)
        try f.finalize()
        return out
    }

    static func gunzip(_ d: Data) throws -> Data {
        let b = Data(d)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return d }
        let flags = b[3]
        var i = 10
        if flags & 4 != 0 { i += 2 + Int(b[i]) + Int(b[i + 1]) << 8 }
        if flags & 8 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }
        if flags & 16 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }
        if flags & 2 != 0 { i += 2 }
        guard i < b.count - 8 else { throw ZipError.corrupt }
        return try raw(b.subdata(in: i..<(b.count - 8)))
    }
}

enum ZipError: LocalizedError {
    case notAZip, corrupt, unsupported, tooLarge
    var errorDescription: String? {
        switch self {
        case .notAZip: "This file is not a ZIP, CBZ or EPUB archive."
        case .corrupt: "This file is damaged."
        case .unsupported: "This file uses a compression method Harbor cannot read."
        case .tooLarge: "This file is too large to open."
        }
    }
}

/// Reads zip archives (CBZ, EPUB) from a memory-mapped file, one entry at a time.
final class ZipArchive: @unchecked Sendable {
    struct Entry: Hashable, Sendable {
        var path: String
        fileprivate var method: Int
        fileprivate var packed: Int
        var size: Int
        fileprivate var offset: Int
    }
    private let data: Data
    let entries: [Entry]
    private let index: [String: Entry]

    convenience init(url: URL) throws { try self.init(data: Data(contentsOf: url, options: .mappedIfSafe)) }

    init(data: Data) throws {
        self.data = data
        func u16(_ i: Int) throws -> Int {
            guard i >= 0, i + 2 <= data.count else { throw ZipError.corrupt }
            return Int(data[data.startIndex + i]) | Int(data[data.startIndex + i + 1]) << 8
        }
        func u32(_ i: Int) throws -> Int { try u16(i) | (try u16(i + 2)) << 16 }
        guard data.count >= 22 else { throw ZipError.notAZip }
        var end = data.count - 22
        let stop = max(0, end - 65_536)
        while end >= stop, try u32(end) != 0x0605_4b50 { end -= 1 }
        guard end >= stop else { throw ZipError.notAZip }
        let count = try u16(end + 10)
        var p = try u32(end + 16)
        var list: [Entry] = []
        list.reserveCapacity(count)
        for _ in 0..<count {
            guard try u32(p) == 0x0201_4b50 else { throw ZipError.corrupt }
            let nameLen = try u16(p + 28)
            guard p + 46 + nameLen <= data.count else { throw ZipError.corrupt }
            let raw = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nameLen))
            let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
            if !name.hasSuffix("/") {
                list.append(Entry(path: name, method: try u16(p + 10), packed: try u32(p + 20),
                                  size: try u32(p + 24), offset: try u32(p + 42)))
            }
            p += 46 + nameLen + (try u16(p + 30)) + (try u16(p + 32))
        }
        entries = list
        index = Dictionary(list.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    subscript(path: String) -> Entry? { index[path] ?? index[path.removingPercentEncoding ?? path] }

    func read(_ e: Entry) throws -> Data {
        let base = data.startIndex + e.offset
        guard e.offset + 30 <= data.count else { throw ZipError.corrupt }
        let n = Int(data[base + 26]) | Int(data[base + 27]) << 8
        let x = Int(data[base + 28]) | Int(data[base + 29]) << 8
        let start = base + 30 + n + x
        guard start + e.packed <= data.endIndex else { throw ZipError.corrupt }
        let body = data.subdata(in: start..<(start + e.packed))
        switch e.method {
        case 0: return body
        case 8: return try Inflate.raw(body, expected: e.size)
        default: throw ZipError.unsupported
        }
    }

    static let imageTypes: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "avif", "heic"]

    /// Comic pages in reading order.
    var images: [Entry] {
        entries.filter {
            Self.imageTypes.contains(($0.path as NSString).pathExtension.lowercased()) && !$0.path.hasPrefix("__MACOSX")
        }
        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
