import SwiftUI
import AppKit

/// A mood or genre's picture and its main colour.
struct CategoryCover: Equatable {
    let url: String
    let tint: Color?
    /// The next two lists' covers, for the fan on hover.
    var more: [String] = []
}

/// The covers of the moods and genres: looked up once (a few at a time, as tiles come into
/// view), with their main colour, kept in memory and for three days on this Mac, per
/// language. The picture is downloaded before the tile is told, so it appears whole.
@MainActor
final class CategoryCovers {
    static let shared = CategoryCovers()
    private static let key = "categoryCovers3"
    private static let life: TimeInterval = 3 * 24 * 3600

    private var memory: [String: CategoryCover?] = [:]
    private var running: [String: Task<CategoryCover?, Never>] = [:]
    /// Four lookups at a time, so a page of tiles doesn't fire forty requests at once.
    private let gate = AsyncSemaphore(4)

    private init() {
        let now = Date().timeIntervalSince1970
        let kept = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String: Any]] ?? [:]
        for (k, v) in kept {
            guard let url = v["url"] as? String, let at = v["at"] as? Double, now - at < Self.life else { continue }
            memory[k] = CategoryCover(url: url, tint: (v["tint"] as? String).flatMap { Color(hexString: $0) },
                                      more: v["more"] as? [String] ?? [])
        }
    }

    func cover(for item: MediaItem) async -> CategoryCover? {
        guard let id = item.browseId else { return nil }
        let key = "\(M.turkish ? "tr" : "en")|\(id)|\(item.params ?? "")"
        if let known = memory[key] {
            if let known = known {
                for url in [known.url] + known.more { _ = await ImageLoader.shared.load(url, maxPixel: 320) }
            }
            return known
        }
        if let task = running[key] { return await task.value }
        let task = Task<CategoryCover?, Never> { [weak self] in
            guard let self else { return nil }
            // The whole lookup (the covers' addresses, their pictures and colour) holds a place.
            await self.gate.wait()
            defer { self.gate.signal() }
            let urls = await YTMusic.shared.categoryCovers(browseId: id, params: item.params)
            guard let url = urls.first else {
                self.memory[key] = .some(nil)
                return nil
            }
            async let picture = ImageLoader.shared.load(url, maxPixel: 320)
            let tint = await ColorExtractor.color(for: url)
            _ = await picture
            for extra in urls.dropFirst() { _ = await ImageLoader.shared.load(extra, maxPixel: 320) }
            let cover = CategoryCover(url: url, tint: tint, more: Array(urls.dropFirst()))
            self.store(cover, for: key)
            return cover
        }
        running[key] = task
        let cover = await task.value
        running[key] = nil
        return cover
    }

    private func store(_ cover: CategoryCover, for key: String) {
        memory[key] = cover
        var kept = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String: Any]] ?? [:]
        var entry: [String: Any] = ["url": cover.url, "at": Date().timeIntervalSince1970, "more": cover.more]
        if let hex = cover.tint.flatMap(Self.hex) { entry["tint"] = hex }
        kept[key] = entry
        UserDefaults.standard.set(kept, forKey: Self.key)
    }

    private static func hex(_ color: Color) -> String? {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let v = [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        return String(format: "#%02X%02X%02X", v[0], v[1], v[2])
    }
}
