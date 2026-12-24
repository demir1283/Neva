import XCTest
import Observation
@testable import Neva

final class PlayerScrubTests: XCTestCase {
    @MainActor
    func testRapidTrackChangesRejectOldReleases() {
        let scrub = PlayerScrub()
        for token in 0..<1000 {
            scrub.preview(135, token: token)
            XCTAssertNil(scrub.finish(135, token: token, currentToken: token + 1))
            XCTAssertNil(scrub.seconds)
            XCTAssertNil(scrub.displayedSecond)
        }
    }

    @MainActor
    func testDelayedCancellationCannotClearNewPreview() {
        let scrub = PlayerScrub()
        scrub.preview(135, token: 1)
        scrub.preview(12.75, token: 2)
        scrub.cancel(token: 1)
        XCTAssertNil(scrub.finish(135, token: 1, currentToken: 2))
        XCTAssertEqual(scrub.seconds, 12.75)
        XCTAssertEqual(scrub.displayedSecond, 12)
        XCTAssertEqual(scrub.finish(13.5, token: 2, currentToken: 2), 13.5)
        XCTAssertNil(scrub.seconds)
        XCTAssertNil(scrub.finish(13.5, token: 2, currentToken: 2))
    }

    @MainActor
    func testInterruptedGestureClearsPreviewWithoutSeeking() {
        let scrub = PlayerScrub()
        scrub.preview(42, token: 3)
        scrub.cancel(token: 3)
        XCTAssertNil(scrub.seconds)
        XCTAssertNil(scrub.displayedSecond)
        XCTAssertNil(scrub.finish(42, token: 3, currentToken: 3))
    }

    @MainActor
    func testClampedSeekKeepsFractionalSeconds() {
        XCTAssertEqual(PlayerScrub.position(x: -1, width: 800, duration: 180), 0)
        XCTAssertEqual(PlayerScrub.position(x: 801, width: 800, duration: 180), 180)
        XCTAssertEqual(PlayerScrub.position(x: 100, width: 800, duration: 180), 22.5)
        XCTAssertEqual(PlayerScrub.position(x: 0, width: 0, duration: 180), 0)
    }

    @MainActor
    func testDuplicatePositionAndSameSecondStaySilent() {
        let scrub = PlayerScrub()
        scrub.update(10.25)
        withObservationTracking { _ = scrub.displayedSecond } onChange: {
            XCTFail("Label changed within the same second")
        }
        scrub.update(10.75)
        withObservationTracking { _ = scrub.seconds } onChange: {
            XCTFail("Duplicate movement updated the line")
        }
        scrub.update(10.75)
    }

    @MainActor
    func testLineAndLabelObserveDifferentChanges() {
        let scrub = PlayerScrub()
        scrub.update(10.25)
        let line = expectation(description: "Fractional movement")
        let label = expectation(description: "Second boundary")
        withObservationTracking { _ = scrub.seconds } onChange: { line.fulfill() }
        withObservationTracking { _ = scrub.displayedSecond } onChange: { label.fulfill() }
        scrub.update(10.25)
        scrub.update(10.75)
        XCTAssertEqual(scrub.seconds, 10.75)
        XCTAssertEqual(scrub.displayedSecond, 10)
        scrub.update(11)
        wait(for: [line, label], timeout: 1)
        scrub.update(0)
        XCTAssertEqual(scrub.displayedSecond, 0)
        scrub.update(nil)
        XCTAssertNil(scrub.seconds)
        XCTAssertNil(scrub.displayedSecond)
    }
}
