import Foundation
import XCTest
@testable import Neva

@MainActor
final class CategoryCoversTests: XCTestCase {
    @MainActor
    private final class Source {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        var now = ContinuousClock.now
        var calls: [String] = []
        var images: [String] = []
        var urls = ["front", "second", "third"]
        var onLookup: (() -> Void)?
        var onImage: (() -> Void)?

        func makeCache() -> CategoryCovers {
            CategoryCovers(defaults: defaults, lookup: { [self] id, _ in
                calls.append(id)
                let reply = urls
                let action = onLookup
                onLookup = nil
                action?()
                return reply
            }, load: { [self] url in
                images.append(url)
                let action = onImage
                onImage = nil
                action?()
            }, color: { _ in nil }, now: { [self] in now })
        }
    }

    func testRemovesLegacyMetadataAndKeepsFanInMemory() async {
        let source = Source()
        source.defaults.set(["old": "cover"], forKey: "categoryCovers3")
        let cache = source.makeCache()
        XCTAssertNil(source.defaults.object(forKey: "categoryCovers3"))
        let first = await cache.cover(browseId: "genre", params: "a")
        let second = await cache.cover(browseId: "genre", params: "a")
        XCTAssertEqual(first?.url, "front")
        XCTAssertEqual(first?.more, ["second", "third"])
        XCTAssertEqual(first, second)
        XCTAssertEqual(source.calls.count, 1)
        _ = await cache.cover(browseId: "genre", params: "b")
        XCTAssertEqual(source.calls.count, 2)
        XCTAssertNil(source.defaults.object(forKey: "categoryCovers3"))
    }

    func testEvictsLeastRecentlyUsedAt128() async {
        let source = Source()
        let cache = source.makeCache()
        for id in 0..<128 { _ = await cache.cover(browseId: String(id), params: nil) }
        for id in ["0", "128", "0", "1"] { _ = await cache.cover(browseId: id, params: nil) }
        XCTAssertEqual(source.calls.count, 130)
        XCTAssertEqual(Array(source.calls.suffix(2)), ["128", "1"])
    }

    func testEmptyResultExpiresOnDemand() async {
        let source = Source()
        let cache = source.makeCache()
        source.urls = []
        _ = await cache.cover(browseId: "genre", params: nil)
        source.urls = ["new"]
        source.now = source.now.advanced(by: .seconds(29))
        let waiting = await cache.cover(browseId: "genre", params: nil)
        XCTAssertNil(waiting)
        XCTAssertEqual(source.calls.count, 1)
        source.now = source.now.advanced(by: .seconds(1))
        let retried = await cache.cover(browseId: "genre", params: nil)
        XCTAssertEqual(retried?.url, "new")
        XCTAssertEqual(source.calls.count, 2)
    }

    func testSwitchDuringLookupDropsOldReply() async {
        let source = Source()
        let cache = source.makeCache()
        source.onLookup = { cache.clear() }
        let old = await cache.cover(browseId: "genre", params: nil)
        XCTAssertNil(old)
        XCTAssertTrue(source.images.isEmpty)
        source.urls = ["new"]
        let current = await cache.cover(browseId: "genre", params: nil)
        XCTAssertEqual(current?.url, "new")
    }

    func testSwitchDuringImageLoadingStopsFanAndCacheWrite() async {
        let source = Source()
        let cache = source.makeCache()
        source.onImage = { cache.clear() }
        let old = await cache.cover(browseId: "genre", params: nil)
        XCTAssertNil(old)
        XCTAssertEqual(source.images, ["front"])
        source.urls = ["new"]
        let current = await cache.cover(browseId: "genre", params: nil)
        XCTAssertEqual(current?.url, "new")
    }

    func testSwitchDuringCacheHitDiscardsOldCover() async {
        let source = Source()
        let cache = source.makeCache()
        _ = await cache.cover(browseId: "genre", params: nil)
        source.onImage = { cache.clear() }
        let old = await cache.cover(browseId: "genre", params: nil)
        XCTAssertNil(old)
        source.urls = ["new"]
        let current = await cache.cover(browseId: "genre", params: nil)
        XCTAssertEqual(current?.url, "new")
        XCTAssertEqual(source.calls.count, 2)
    }
}
