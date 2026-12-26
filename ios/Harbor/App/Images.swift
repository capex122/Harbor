import ImageIO
import SwiftUI

/// Pictures are decoded once, at the size they are shown. A full-size poster costs about ten times the memory
/// and work of the one that ends up on screen.
final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession

    private init() {
        memory.totalCostLimit = 80 << 20
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 300 << 20, directory: URL.cachesDirectory.appending(path: "images"))
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpMaximumConnectionsPerHost = 6
        c.timeoutIntervalForRequest = 30
        session = URLSession(configuration: c)
    }

    private func key(_ u: URL, _ px: CGFloat) -> NSString { "\(Int(px))|\(u.absoluteString)" as NSString }
    func cached(_ url: URL, maxPixel: CGFloat) -> UIImage? { memory.object(forKey: key(url, maxPixel)) }

    func image(_ url: URL, maxPixel: CGFloat, headers: [String: String] = [:]) async -> UIImage? {
        if let hit = cached(url, maxPixel: maxPixel) { return hit }
        let data: Data?
        if url.isFileURL { data = try? Data(contentsOf: url) } else {
            var r = URLRequest(url: url)
            headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
            guard let (d, resp) = try? await session.data(for: r), ((resp as? HTTPURLResponse)?.statusCode ?? 200) < 400 else { return nil }
            data = d
        }
        guard !Task.isCancelled, let data, let image = Self.decode(data, maxPixel: maxPixel) else { return nil }
        memory.setObject(image, forKey: key(url, maxPixel), cost: Int(image.size.width * image.size.height * image.scale * image.scale) * 4)
        return image
    }

    static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    func dropMemory() { memory.removeAllObjects() }
    func clear() { dropMemory(); session.configuration.urlCache?.removeAllCachedResponses() }
}

/// Fills the space it is given; `side` is the longest side in points.
struct RemoteImage: View {
    var url: URL?
    var side: CGFloat
    var headers: [String: String] = [:]
    var mode: ContentMode = .fill
    var placeholder = "film"
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    init(_ string: String?, side: CGFloat, mode: ContentMode = .fill, placeholder: String = "film") {
        self.init(url: string.flatMap(URL.init(string:)), side: side, mode: mode, placeholder: placeholder)
    }
    init(url: URL?, side: CGFloat, headers: [String: String] = [:], mode: ContentMode = .fill, placeholder: String = "film") {
        self.url = url; self.side = side; self.headers = headers; self.mode = mode; self.placeholder = placeholder
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: mode) }
                else if !placeholder.isEmpty { Image(systemName: placeholder).foregroundStyle(Theme.muted.opacity(0.4)) }
            }
            .clipped()
            .task(id: url) {
                guard let url else { image = nil; return }
                let px = side * scale
                image = ImageStore.shared.cached(url, maxPixel: px)
                if image == nil { image = await ImageStore.shared.image(url, maxPixel: px, headers: headers) }
            }
            .accessibilityHidden(true)
    }
}
