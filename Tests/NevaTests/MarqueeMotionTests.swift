import XCTest
@testable import Neva

final class MarqueeMotionTests: XCTestCase {
    private typealias Request = MarqueeMotion.Request

    func testVisibilityAndOverflow() {
        XCTAssertNil(Request(id: "a", overflow: 2, visible: true, reduceMotion: false))
        XCTAssertNil(Request(id: "a", overflow: 261, visible: false, reduceMotion: false))
        XCTAssertNil(Request(id: "a", overflow: 261, visible: true, reduceMotion: true))
        XCTAssertNil(Request(id: "a", overflow: .infinity, visible: true, reduceMotion: false))
    }

    func testOriginalSpeedAndMinimumDuration() {
        XCTAssertEqual(Request(id: "a", overflow: 32, visible: true, reduceMotion: false)?.duration, 1.2)
        XCTAssertEqual(Request(id: "a", overflow: 261, visible: true, reduceMotion: false)?.duration, 8.15625)
    }

    @MainActor
    func testHoverReplacesPendingGlideAndStopClearsOffset() async throws {
        let motion = MarqueeMotion()
        let request = Request(id: "a", overflow: 64, visible: true, reduceMotion: false)
        motion.start(request)
        motion.start(request, hover: true)
        for _ in 0..<100 where motion.offset == 0 { await Task.yield() }
        XCTAssertEqual(motion.offset, 64)
        motion.start(nil)
        XCTAssertEqual(motion.offset, 0)
        try await Task.sleep(for: .milliseconds(950))
        XCTAssertEqual(motion.offset, 0)
    }

    @MainActor
    func testOldSongCannotResetNewGlide() async {
        let motion = MarqueeMotion()
        motion.start(Request(id: "a", overflow: 261, visible: true, reduceMotion: false), hover: true)
        for _ in 0..<100 where motion.offset == 0 { await Task.yield() }
        XCTAssertEqual(motion.offset, 261)
        motion.start(Request(id: "b", overflow: 100, visible: true, reduceMotion: false), hover: true)
        for _ in 0..<100 where motion.offset == 0 { await Task.yield() }
        XCTAssertEqual(motion.offset, 100)
        motion.stop()
        XCTAssertEqual(motion.offset, 0)
    }
}
