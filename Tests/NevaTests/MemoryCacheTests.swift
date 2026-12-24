import Foundation
import XCTest
@testable import Neva

final class MemoryCacheTests: XCTestCase {
    func testReadsAndUpdatesPromoteEntries() {
        let cache = LRUCache<Int>(limit: 3)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        cache.insert(3, for: "c")
        XCTAssertEqual(cache.value(for: "a"), 1)
        cache.insert(4, for: "d")
        XCTAssertNil(cache.value(for: "b"))
        cache.insert(5, for: "c")
        cache.trim(to: 1)
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.value(for: "c"), 5)
        cache.trim(to: 0)
        cache.insert(6, for: "e")
        XCTAssertNil(cache.value(for: "c"))
        XCTAssertEqual(cache.value(for: "e"), 6)
    }

    func testEvictedValuesAreReleased() {
        let cache = LRUCache<NSObject>(limit: 1)
        var object: NSObject? = NSObject()
        weak var previous = object
        cache.insert(object!, for: "a")
        object = nil
        XCTAssertNotNil(previous)
        cache.insert(NSObject(), for: "b")
        XCTAssertNil(previous)
    }

    private struct Contents: PageCacheContent {
        let cachedItemCount: Int
    }

    @MainActor
    func testVisitsProtectPagesButPassiveReadsDoNotRenewOrPromote() {
        let cache = PageCache { 0 }
        for i in 0..<120 { cache.store(i, for: "page\(i)", lifetime: 600) }
        let expiry = cache.expiry("page0")
        for _ in 0..<100 {
            cache.visit("page0")
            _ = cache.value("page1", as: Int.self)
        }
        for i in 120..<260 { cache.store(i, for: "page\(i)", lifetime: 600) }
        XCTAssertEqual(cache.value("page0", as: Int.self), 0)
        XCTAssertEqual(cache.expiry("page0"), expiry)
        XCTAssertNil(cache.value("page1", as: Int.self))
        for i in 240..<260 { cache.visit("page\(i)") }
        cache.store(260, for: "page260", lifetime: 600)
        XCTAssertNil(cache.value("page0", as: Int.self))
    }

    @MainActor
    func testBudgetAccountsForReplacementRemovalAndOversizedPages() {
        let cache = PageCache(itemLimit: 10) { 0 }
        func put(_ key: String, _ cost: Int) {
            cache.store(Contents(cachedItemCount: cost), for: key, lifetime: 600)
        }
        func cost(_ key: String) -> Int? { cache.value(key, as: Contents.self)?.cachedItemCount }
        put("A", 8)
        put("A", 2)
        put("B", 8)
        XCTAssertEqual(cost("A"), 2)
        put("B", 11)
        XCTAssertNil(cost("B"))
        XCTAssertEqual(cost("A"), 2)
        put("C", 8)
        cache.forget { $0 == "C" }
        put("D", 8)
        XCTAssertEqual(cost("A"), 2)
        cache.clear()
        put("E", 4)
        put("F", 3)
        put("G", 3)
        cache.visit("F")
        cache.trimForMemoryPressure(critical: false)
        XCTAssertNil(cost("E"))
        XCTAssertNil(cost("G"))
        XCTAssertEqual(cost("F"), 3)
        cache.trimForMemoryPressure(critical: true)
        put("H", 10)
        XCTAssertEqual(cost("H"), 10)
    }

    @MainActor
    func testExpiredBeforeFreshAndSearchVisitsStayBounded() {
        let cache = PageCache(itemLimit: 2) { 0 }
        cache.store(1, for: "first", lifetime: 600)
        cache.store(2, for: "stale", lifetime: 0)
        cache.visit("stale")
        cache.store(3, for: "last", lifetime: 600)
        XCTAssertNil(cache.value("stale", as: Int.self))
        XCTAssertEqual(cache.value("first", as: Int.self), 1)
        let searches = PageCache { 0 }
        for i in 0..<10 { searches.store(i, for: "search|\(i)", lifetime: 300) }
        searches.visit("search|0")
        searches.store(10, for: "search|10", lifetime: 300)
        XCTAssertEqual(searches.value("search|0", as: Int.self), 0)
        XCTAssertNil(searches.value("search|1", as: Int.self))
    }

    @MainActor
    func testPagePressureRemovesExpiredThenOldest() {
        let cache = PageCache { 0 }
        for i in 0..<90 { cache.store(i, for: "page\(i)", lifetime: 600) }
        cache.store(100, for: "expired", lifetime: -1)
        cache.trimForMemoryPressure(critical: false)
        XCTAssertNil(cache.value("expired", as: Int.self))
        XCTAssertNil(cache.value("page29", as: Int.self))
        XCTAssertEqual(cache.value("page30", as: Int.self), 30)
        XCTAssertEqual(cache.value("page89", as: Int.self), 89)
        cache.trimForMemoryPressure(critical: true)
        XCTAssertNil(cache.value("page89", as: Int.self))
    }

    @MainActor
    private final class Source: CommandSource {
        var channels = 0
        var sets = 0
        var onRequest: (() -> Void)?

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            onRequest?()
            let data: Data
            if name == "channelPhotos", let ids = args["ids"] as? [String] {
                channels += ids.count
                data = try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: ids.map { ($0, "image-" + $0) }))
            } else if name == "tracklist" {
                sets += 1
                data = Data(#"{"entries":[]}"#.utf8)
            } else {
                throw EngineError.notReady
            }
            return try JSONDecoder().decode(type, from: data)
        }
    }

    @MainActor
    func testBatchLargerThanCacheKeepsAllResults() async {
        let source = Source()
        let store = CatalogStore(source: source)
        let ids = (0..<1_025).map { "UC\($0)" }
        let first = await store.channelPhotos(ids)
        XCTAssertEqual(first.count, ids.count)
        XCTAssertEqual(source.channels, ids.count)
        let second = await store.channelPhotos(ids)
        XCTAssertEqual(first, second)
        XCTAssertEqual(source.channels, ids.count + 25)
        store.trimForMemoryPressure(critical: false)
        let third = await store.channelPhotos(ids)
        XCTAssertEqual(first, third)
        XCTAssertEqual(source.channels, ids.count + 25 + 525)
    }

    @MainActor
    func testSetlistLimitAndCriticalPressureDuringRead() async {
        let source = Source()
        let store = CatalogStore(source: source)
        for i in 0..<100 { _ = await store.tracklist(videoId: "\(i)", duration: 3600) }
        _ = await store.tracklist(videoId: "0", duration: 3600)
        _ = await store.tracklist(videoId: "100", duration: 3600)
        _ = await store.tracklist(videoId: "0", duration: 3600)
        XCTAssertEqual(source.sets, 101)
        _ = await store.tracklist(videoId: "1", duration: 3600)
        XCTAssertEqual(source.sets, 102)
        source.onRequest = { [weak store] in store?.trimForMemoryPressure(critical: true) }
        let active = await store.tracklist(videoId: "101", duration: 3600)
        XCTAssertNotNil(active)
        source.onRequest = nil
        _ = await store.tracklist(videoId: "0", duration: 3600)
        XCTAssertEqual(source.sets, 104)
    }
}
