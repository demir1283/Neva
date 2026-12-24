import XCTest
@testable import Neva

final class PlaybackMetricsTests: XCTestCase {
    @MainActor
    func testSupersededAndFailedAttemptsNeverEnterSamples() {
        var lines: [String] = []
        let metrics = PlaybackMetrics { lines.append($0) }
        let first = metrics.begin(.selection)
        first.mark(.playing)
        let second = metrics.begin(.next)
        first.mark(.progress)
        second.finish(.failed)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("outcome=cancelled"))
        XCTAssertTrue(lines[1].contains("outcome=failed"))
        XCTAssertFalse(lines.joined().contains("P95"))
    }

    @MainActor
    func testMilestonesAreRelativeToSelectionAndOnlyCountOnce() {
        var lines: [String] = []
        let metrics = PlaybackMetrics { lines.append($0) }
        let t = ContinuousClock.now
        let a = metrics.begin(.selection, at: t)
        a.mark(.endpoint, at: t + .milliseconds(50))
        a.mark(.ready, at: t + .milliseconds(90))
        a.mark(.ready, at: t + .milliseconds(99))
        a.mark(.progress, at: t + .milliseconds(130))
        XCTAssertTrue(lines.isEmpty)
        a.mark(.playing, at: t + .milliseconds(100))
        a.finish(.failed)
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("endpointMs=50 readyMs=90 playingMs=100 progressMs=130"))
    }

    @MainActor
    func testRollingRanksAndScenarioIsolation() {
        var line = ""
        let metrics = PlaybackMetrics { line = $0 }
        func complete(_ cached: Bool, _ ms: Int) {
            let a = metrics.begin(.automatic)
            a.cached = cached
            a.mark(.playing)
            a.mark(.progress, at: a.start + .milliseconds(ms))
        }
        for ms in 1...101 { complete(false, ms) }
        XCTAssertTrue(line.contains("n=100 progressP50Ms=51 progressP95Ms=96"))
        complete(true, 10)
        XCTAssertTrue(line.contains("n=1 progressP50Ms=10"))
        metrics.reset()
        complete(false, 20)
        XCTAssertTrue(line.contains("n=1 progressP50Ms=20"))
    }

    @MainActor
    func testManualTimingAndAccountReset() {
        let metrics = PlaybackMetrics { _ in }
        let t = ContinuousClock.now
        XCTAssertFalse(metrics.begin(.selection, at: t).rapid)
        XCTAssertTrue(metrics.begin(.next, at: t + .milliseconds(999)).rapid)
        XCTAssertFalse(metrics.begin(.previous, at: t + .milliseconds(1999)).rapid)
        let last = metrics.begin(.queue, at: t + .seconds(2))
        metrics.reset()
        XCTAssertTrue(last.finished)
        XCTAssertFalse(metrics.begin(.next, at: t + .seconds(2)).rapid)
    }
}
