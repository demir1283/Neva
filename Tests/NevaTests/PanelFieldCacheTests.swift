import SwiftUI
import XCTest
@testable import Neva

final class PanelFieldCacheTests: XCTestCase {
    private func key(width: CGFloat = 306, fieldWidth: CGFloat = 1440, phase: Double = 0,
                     accent: Color = .blue, intensity: Double = 0.42, scheme: ColorScheme = .dark,
                     scale: CGFloat = 2) -> PanelFieldCache.Key {
        .init(frame: CGRect(x: 1134, y: 0, width: width, height: 900),
              field: CGSize(width: fieldWidth, height: 900), t: phase, accent: accent,
              k: intensity, scheme: scheme, scale: scale)
    }

    @MainActor
    func testReusesOnlyTheLatestMatchingPanelImage() throws {
        let cache = PanelFieldCache()
        let first = try XCTUnwrap(cache.image(for: key()))
        XCTAssertEqual(first.width, 612)
        XCTAssertEqual(first.height, 1800)
        XCTAssertTrue(first === cache.image(for: key()))
        for change in [key(width: 300), key(fieldWidth: 1500), key(phase: 42),
                       key(accent: .red), key(intensity: 0.2), key(scheme: .light), key(scale: 1)] {
            let previous = try XCTUnwrap(cache.image(for: key()))
            let image = try XCTUnwrap(cache.image(for: change))
            XCTAssertFalse(previous === image)
            XCTAssertTrue(image === cache.image(for: change))
            XCTAssertFalse(previous === cache.image(for: key()))
        }
        let current = try XCTUnwrap(cache.image(for: key()))
        cache.clear()
        XCTAssertFalse(current === cache.image(for: key()))
    }

    @MainActor
    func testOversizedPanelFallsBackAndReleasesCacheEntry() throws {
        let cache = PanelFieldCache()
        let first = try XCTUnwrap(cache.image(for: key()))
        XCTAssertNil(cache.image(for: key(width: 2000)))
        XCTAssertNil(cache.image(for: key(scale: 0)))
        XCTAssertFalse(first === cache.image(for: key()))
    }
}
