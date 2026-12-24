import Foundation
import XCTest
@testable import Neva

@MainActor
final class HomeLifecycleTests: XCTestCase {
    func testHiddenAwayAndSupersededLoads() {
        func key(_ session: Int = 1, refresh: Int = 0, visible: Bool = true,
                 home: Bool = true, chip: FilterChip? = nil) -> HomeLoadKey? {
            HomeLoadKey(session: session, chip: chip, refresh: refresh,
                        listens: 0, visible: visible, atHome: home)
        }
        XCTAssertNil(key(0))
        XCTAssertNil(key(visible: false))
        XCTAssertNil(key(home: false))
        XCTAssertNotNil(key())
        let chip = FilterChip(title: "Jazz", params: nil, browseId: "A", selected: false)
        XCTAssertNotEqual(key(), key(chip: chip))
        for i in 1...100 {
            XCTAssertNotEqual(key(i), key(i + 1))
            XCTAssertNotEqual(key(i), key(i, refresh: i))
        }
    }

    func testAnotherSessionDoesNotShowTheLastPage() {
        let page = BrowsePage(header: nil, chips: [], sections: [], continuation: nil)
        let open = HomePageState(session: 7, page: HomeSnapshot(page), pageKey: PageCache.home(nil))
        XCTAssertNotNil(open.current(session: 7)?.page)
        XCTAssertNil(open.current(session: 8))
        XCTAssertNil(HomePageState(session: 0).current(session: 0))
    }

    func testListensCountFromLastSuccessfulBuild() {
        var count = 13
        let cache = PageCache { count }
        let key = PageCache.home(nil)
        cache.store(1, for: key, lifetime: PageCache.Lifetime.home)
        for i in 1...5 {
            count += 1
            XCTAssertEqual(cache.isFresh(key), i < 5)
        }
    }

    func testLeavingCancelsJobsEvenWhileAwaitingTheirValues() async throws {
        for _ in 0..<100 {
            let (started, signal) = AsyncStream<Void>.makeStream()
            let load = Task {
                try await HomeBuildTasks.run { jobs in
                    let child = jobs.start {
                        signal.finish()
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        return Task.isCancelled
                    }
                    return await child.value
                }
            }
            for await _ in started {}
            load.cancel()
            let stopped = try await load.value
            XCTAssertTrue(stopped)
        }
    }
}
