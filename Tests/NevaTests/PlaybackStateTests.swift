import Foundation
import XCTest
import Observation
@testable import Neva

final class PlaybackStateTests: XCTestCase {
    private let song = TrackInfo(videoId: "a", title: "Song", artist: "Artist", album: "",
                                 artwork: nil, duration: 180, links: [])
    private let now = Date(timeIntervalSinceReferenceDate: 1000)

    @MainActor
    func testOnlyPreviousAndNextRowsObserveTransitionsIncludingDuplicates() {
        let state = PlaybackState()
        let next = TrackInfo(videoId: "b", title: "Next", artist: "", album: "",
                             artwork: nil, duration: 90, links: [])
        let first = expectation(description: "Restored row")
        withObservationTracking {
            XCTAssertFalse(state.isCurrent(nil))
            XCTAssertFalse(state.isCurrent("a"))
        } onChange: { first.fulfill() }
        state.restore(song, at: 15)
        wait(for: [first], timeout: 1)

        let changes = ["a", "a", "b", "b"].map { id in
            let change = expectation(description: "Transition for \(id)")
            withObservationTracking {
                XCTAssertEqual(state.isCurrent(id), id == "a")
            } onChange: { change.fulfill() }
            return change
        }
        withObservationTracking {
            _ = state.isCurrent("unrelated")
            _ = state.isCurrent(nil)
        } onChange: { XCTFail("Unrelated row invalidated") }
        state.start(next, at: 0, requested: now)
        wait(for: changes, timeout: 1)
        XCTAssertFalse(state.isCurrent("a"))
        XCTAssertTrue(state.isCurrent("b"))

        let cleared = expectation(description: "Current row cleared on reset")
        withObservationTracking {
            _ = state.isCurrent("b")
        } onChange: { cleared.fulfill() }
        state.resetAccount()
        wait(for: [cleared], timeout: 1)
        XCTAssertFalse(state.isCurrent("b"))
        XCTAssertFalse(state.isCurrent(nil))
    }

    @MainActor
    func testDurationChangeNotifiesMetadataButNotRowIdentity() {
        let state = PlaybackState()
        let unknown = TrackInfo(videoId: "a", title: "Song", artist: "", album: "",
                                artwork: nil, duration: 0, links: [])
        state.start(unknown, at: 0, requested: now)
        let metadata = expectation(description: "Duration updated")
        withObservationTracking {
            _ = state.track
        } onChange: { metadata.fulfill() }
        withObservationTracking {
            _ = state.isCurrent("a")
        } onChange: { XCTFail("Same video invalidated row identity") }
        state.streamReady(ResolvedStream(url: URL(string: "https://media.example.invalid/audio")!,
                                         headers: [:], label: "AAC", duration: 180, expires: .distantFuture))
        wait(for: [metadata], timeout: 1)
        XCTAssertEqual(state.track?.duration, 180)
        state.setPosition(30)
        state.toggle(at: 30)
        state.restore(song, at: 0)
        XCTAssertTrue(state.isCurrent("a"))
    }

    @MainActor
    func testBufferingAndLatePlayerUpdates() {
        let state = PlaybackState()
        state.start(song, at: 20, requested: now)
        XCTAssertFalse(state.update(playing: false, buffering: false, time: 99, now: now))
        XCTAssertTrue(state.isPlaying)
        XCTAssertEqual(state.position, 20)
        let stream = ResolvedStream(url: URL(string: "https://media.example.invalid/audio")!,
                                    headers: [:], label: "AAC", duration: 180, expires: .distantFuture)
        state.streamReady(stream)
        XCTAssertTrue(state.update(playing: true, buffering: false, time: 20, now: now))
        XCTAssertEqual(state.position(at: now.addingTimeInterval(2)), 22)
        XCTAssertTrue(state.update(playing: true, buffering: true, time: 22, now: now.addingTimeInterval(2)))
        XCTAssertEqual(state.position(at: now.addingTimeInterval(8)), 22)
        XCTAssertTrue(state.update(playing: true, buffering: false, time: 22, now: now.addingTimeInterval(8)))
        XCTAssertEqual(state.position(at: now.addingTimeInterval(300)), 180)
    }

    @MainActor
    func testSeekAndPauseIgnoreStalePlayerTimes() {
        let state = PlaybackState()
        state.restore(song, at: 10)
        state.toggle(at: 10, now: now)
        state.seek(to: 75, hasItem: true, now: now)
        state.tick(11, now: now.addingTimeInterval(0.2))
        XCTAssertFalse(state.update(playing: false, buffering: false, time: 10, now: now.addingTimeInterval(0.3)))
        XCTAssertTrue(state.isPlaying)
        XCTAssertEqual(state.position, 75)
        state.toggle(at: 76, now: now.addingTimeInterval(1))
        XCTAssertFalse(state.update(playing: true, buffering: false, time: 76, now: now.addingTimeInterval(1.1)))
        XCTAssertFalse(state.isPlaying)
        XCTAssertEqual(state.position(at: now.addingTimeInterval(2)), 76)
    }

    @MainActor
    func testRestoreSeekAndAccountReset() {
        let state = PlaybackState()
        state.restore(song, at: 179)
        XCTAssertEqual(state.resumeAt, 0)
        state.seek(to: 36, hasItem: false, now: now)
        XCTAssertEqual(state.resumeAt, 36)
        state.beginLoading()
        state.resetAccount()
        XCTAssertNil(state.track)
        XCTAssertNil(state.resumeAt)
        XCTAssertFalse(state.resolving)
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.isPlaying)
        XCTAssertEqual(state.position, 0)
    }

    @MainActor
    func testFallbacksAndConsecutiveFailureLimit() {
        let recovery = PlaybackRecovery()
        XCTAssertEqual(recovery.action(for: .resumeFile, position: 24, hasUpcoming: true), .retry(at: 24))
        XCTAssertEqual(recovery.action(for: .useAnonymous, position: 24, hasUpcoming: true), .retry(at: 24))
        XCTAssertEqual(recovery.action(for: .refreshAddress, position: 24, hasUpcoming: true), .retry(at: 24))
        XCTAssertEqual(recovery.action(for: .skip, position: 0, hasUpcoming: true), .advance)
        XCTAssertEqual(recovery.action(for: .skip, position: 0, hasUpcoming: true), .advance)
        XCTAssertEqual(recovery.action(for: .skip, position: 0, hasUpcoming: true), .stop)
        recovery.reset()
        XCTAssertEqual(recovery.action(for: .skip, position: 0, hasUpcoming: true), .advance)
        XCTAssertEqual(recovery.action(for: .skip, position: 0, hasUpcoming: false), .stop)
    }

    @MainActor
    func testRetryPositionSurvivesBufferingAndSuspension() {
        let state = PlaybackState()
        state.start(song, at: 74, requested: now)
        state.streamReady(ResolvedStream(url: URL(string: "https://media.example.invalid/audio")!,
                                         headers: [:], label: "AAC", duration: 180, expires: .distantFuture))
        _ = state.update(playing: true, buffering: true, time: 0, now: now)
        state.tick(0, now: now.addingTimeInterval(2))
        XCTAssertEqual(state.position, 74)
        state.suspendAfterFailure("offline", at: state.position)
        XCTAssertFalse(state.isPlaying)
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.resolving)
        XCTAssertEqual(state.resumeAt, 74)
        state.seek(to: 81, hasItem: false)
        XCTAssertEqual(state.resumeAt, 81)
    }

    @MainActor
    func testNewRequestCancelsDelayedSkip() async throws {
        let recovery = PlaybackRecovery()
        var advanced = false
        recovery.scheduleAdvance { advanced = true }
        recovery.reset()
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertFalse(advanced)
    }
}
