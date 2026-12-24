import AppKit
import XCTest
@testable import Neva

@MainActor
final class ImageLoaderTests: XCTestCase {
    private let large = "https://lh3.googleusercontent.com/fixture=w544-h544-l90-rj"
    private let small = "https://lh3.googleusercontent.com/fixture=w120-h120-l90-rj"

    private func png(_ side: Int = 544) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func waitFor(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(condition())
    }

    func testSizeKeysKeepHostsTransformsAndQueriesSeparate() {
        let key = ArtworkSource(large).key
        XCTAssertEqual(key, ArtworkSource(small).key)
        XCTAssertNotEqual(key, ArtworkSource(small + "-c").key)
        XCTAssertNotEqual(key, ArtworkSource(small + "?x=y").key)
        XCTAssertNil(ArtworkSource(small + "?x=y").fallback)
        XCTAssertNotEqual(key, ArtworkSource(small.replacingOccurrences(of: "h120", with: "h60")).key)
        XCTAssertNil(ArtworkSource("https://googleusercontent.com.invalid/x=s96").fallback)
        XCTAssertEqual(ArtworkSource("https://yt3.ggpht.com/a=s96-c").key,
                       ArtworkSource("https://yt3.ggpht.com/a=s512-c").key)
    }

    func testConcurrentReadersShareDownloadAndDecodedImage() async throws {
        let data = try png()
        var calls = 0
        var release: CheckedContinuation<Void, Never>?
        let loader = ImageLoader { _ in
            calls += 1
            await withCheckedContinuation { release = $0 }
            return data
        }
        let first = Task { await loader.load(large, maxPixel: 480) }
        await waitFor { release != nil }
        let others = (0..<16).map { _ in Task { await loader.load(small, maxPixel: 96) } }
        await Task.yield()
        release?.resume()
        let primary = await first.value
        XCTAssertNotNil(primary)
        for job in others {
            let result = await job.value
            XCTAssertTrue(result === primary)
        }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(loader.cached(small, maxPixel: 96) === primary)
    }

    func testSizeUpgradeUsesBytesAndNeverDowngrades() async throws {
        let data = try png()
        var calls = [String]()
        let loader = ImageLoader { url in calls.append(url); return data }
        let thumb = await loader.load(large, maxPixel: 96)
        let full = await loader.load(large, maxPixel: 480)
        let again = await loader.load(small, maxPixel: 120)
        XCTAssertEqual(thumb?.size.width, 96)
        XCTAssertEqual(full?.size.width, 480)
        XCTAssertTrue(full === again)
        XCTAssertEqual(calls, [large])
        loader.clear()
        _ = await loader.load(small, maxPixel: 96)
        XCTAssertNil(loader.cached(large, maxPixel: 480))
        _ = await loader.load(large, maxPixel: 480)
        XCTAssertEqual(calls, [large, small, large])
    }

    func testOnlyLastReaderCancelsDownload() async throws {
        var started = 0
        var stopped = 0
        let loader = ImageLoader { _ in
            started += 1
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { stopped += 1 }
            return nil
        }
        let first = Task { await loader.load(large) }
        await waitFor { started == 1 }
        let second = Task { await loader.load(large) }
        await Task.yield()
        first.cancel()
        let dropped = await first.value
        XCTAssertNil(dropped)
        XCTAssertEqual(stopped, 0)
        second.cancel()
        let last = await second.value
        XCTAssertNil(last)
        await waitFor { stopped == 1 }
        XCTAssertEqual(started, 1)
        XCTAssertFalse(loader.isKept(large))
    }

    func testPressureKeepsVisibleRequestButAccountClearRejectsIt() async throws {
        let data = try png()
        for reset in [false, true] {
            var release: CheckedContinuation<Void, Never>?
            let loader = ImageLoader { _ in
                await withCheckedContinuation { release = $0 }
                return data
            }
            let reader = Task { await loader.load(large) }
            await waitFor { release != nil }
            if reset { loader.clear() } else { loader.purgeCachedImages() }
            release?.resume()
            let image = await reader.value
            XCTAssertEqual(image == nil, reset)
            XCTAssertFalse(loader.isKept(large))
        }
    }

    func testCostLimitPromotesReplacesAndTrims() {
        let cache = LRUCache<Int>(limit: 3, costLimit: 10)
        cache.insert(1, for: "a", cost: 5)
        cache.insert(2, for: "b", cost: 5)
        _ = cache.value(for: "a")
        cache.insert(3, for: "c", cost: 4)
        XCTAssertNil(cache.value(for: "b"))
        XCTAssertEqual(cache.totalCost, 9)
        cache.insert(4, for: "c", cost: 8)
        XCTAssertEqual(cache.totalCost, 8)
        cache.insert(5, for: "d", cost: 11)
        XCTAssertEqual(cache.count, 1)
        cache.trim(to: 0)
        XCTAssertEqual(cache.totalCost, 0)
    }
}
