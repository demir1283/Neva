import SwiftUI

/// A mood or genre's picture and its main colour.
struct CategoryCover: Equatable {
    let url: String
    let tint: Color?
    /// The next two lists' covers, for the fan on hover.
    var more: [String] = []
}

/// Session-only metadata. ImageLoader owns the actual pictures.
@MainActor
final class CategoryCovers {
    private enum Entry {
        case ready(CategoryCover)
        case retryAfter(ContinuousClock.Instant)
    }

    private let memory = LRUCache<Entry>(limit: 128)
    private let running = InFlight<CategoryCover?>()
    private let gate = AsyncSemaphore(4)
    private var generation = 0
    private let lookup: @MainActor (String, String?) async -> [String]
    private let load: @MainActor @Sendable (String) async -> Void
    private let color: @MainActor (String) async -> Color?
    private let now: @MainActor () -> ContinuousClock.Instant

    init(defaults: UserDefaults = .standard,
         lookup: @escaping @MainActor (String, String?) async -> [String] = {
             await YTMusic.shared.categoryCovers(browseId: $0, params: $1)
         },
         load: @escaping @MainActor @Sendable (String) async -> Void = {
             _ = await ImageLoader.shared.load($0, maxPixel: 320)
         },
         color: @escaping @MainActor (String) async -> Color? = { await ColorExtractor.color(for: $0) },
         now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        defaults.removeObject(forKey: "categoryCovers3")
        self.lookup = lookup
        self.load = load
        self.color = color
        self.now = now
    }

    func clear() {
        generation += 1
        running.cancelAll()
        memory.trim(to: 0)
    }

    func cover(browseId: String, params: String?) async -> CategoryCover? {
        guard !Task.isCancelled else { return nil }
        let key = "\(M.language.rawValue)|\(browseId)|\(params ?? "")"
        let start = generation
        let result = await running.run(key) { [self] in
            guard !Task.isCancelled else { return nil }
            await gate.wait()
            defer { gate.signal() }
            guard !Task.isCancelled, generation == start else { return nil }

            switch memory.value(for: key) {
            case .ready(let cover):
                for url in [cover.url] + cover.more {
                    guard !Task.isCancelled else { return nil }
                    await load(url)
                }
                return cover
            case .retryAfter(let deadline) where now() < deadline:
                return nil
            default:
                break
            }

            let urls = await lookup(browseId, params)
            guard !Task.isCancelled, generation == start else { return nil }
            guard let url = urls.first else {
                // Retry on a subsequent request, without a background timer.
                memory.insert(.retryAfter(now().advanced(by: .seconds(30))), for: key)
                return nil
            }
            async let picture: Void = load(url)
            let tint = await color(url)
            await picture
            for extra in urls.dropFirst() {
                guard !Task.isCancelled else { return nil }
                await load(extra)
            }
            guard !Task.isCancelled, generation == start else { return nil }
            let cover = CategoryCover(url: url, tint: tint, more: Array(urls.dropFirst()))
            memory.insert(.ready(cover), for: key)
            return cover
        }
        return generation == start && !Task.isCancelled ? result : nil
    }
}
