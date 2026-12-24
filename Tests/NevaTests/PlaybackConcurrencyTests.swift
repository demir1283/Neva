import Foundation
import XCTest
@testable import Neva

/// Exercise the boundaries between stores without audio devices or real requests.
@MainActor
final class PlaybackConcurrencyTests: XCTestCase {
    @MainActor
    private final class Source: PlaybackSource {
        let loggedIn = true
        let streamRoute = StreamRoute(bridge: nil, playerJS: nil, sts: nil, visitorData: nil)
        var respond: (String, [String: Any]) async throws -> String = { _, _ in "{}" }

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            let json = try await respond(name, args)
            return try JSONDecoder().decode(type, from: Data(json.utf8))
        }
    }

    private let song = TrackInfo(videoId: "a", title: "Song", artist: "Artist", album: "",
                                 artwork: nil, duration: 180, links: [])
    private let file = ResolvedStream(url: URL(string: "https://media.example.invalid/audio")!,
                                      headers: [:], label: "AAC", duration: 180, expires: .distantFuture)

    private func waitUntil(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !done() {
            if ContinuousClock.now >= deadline { throw EngineError.notReady }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func testLateIndexCannotUndoConfirmedUnlike() async throws {
        let source = Source()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ratings = RatingStore(source: source, defaults: defaults)
        var reading = false
        var confirmed = false
        source.respond = { [self] name, _ in
            guard name == "playlistIndex" else { return "{}" }
            reading = true
            try await waitUntil { confirmed }
            return #"{"editable":false,"title":"LM","tracks":[{"v":"a","t":"Song","a":"Artist"},{"v":"b","t":"Other","a":"Artist"}]}"#
        }
        let refresh = Task { await ratings.refreshLikedIndex() }
        try await waitUntil { reading }
        ratings.submit("a", .indifferent, track: nil) { confirmed = true }
        await refresh.value
        XCTAssertTrue(confirmed)
        XCTAssertEqual(ratings.resolvedLike(.indifferent, song), .indifferent)
        let other = TrackInfo(videoId: "b", title: "Other", artist: "Artist", album: "",
                              artwork: nil, duration: 180, links: [])
        XCTAssertEqual(ratings.resolvedLike(nil, other), .like)
    }

    func testReplayIgnoresFirstTicketArrivingLast() async throws {
        let source = Source()
        let tracker = ListenTracker(source: source)
        let entry = QueueEntry(index: 0, title: "Song", subtitle: "", duration: "3:00",
                               thumbnail: nil, selected: true, videoId: "a")
        var starts = 0
        var reports: [String] = []
        var firstReturned = false
        source.respond = { [self] name, args in
            if name == "trackStart" {
                starts += 1
                if starts == 1 {
                    try await waitUntil { !reports.isEmpty }
                    firstReturned = true
                    return #"{"session":"first"}"#
                }
                return #"{"session":"second"}"#
            }
            if let session = args["session"] as? String { reports.append(session) }
            return "{}"
        }
        for number in 1...2 {
            tracker.begin(entry, startAt: 0)
            for i in 1...11 { tracker.note(Double(i), playing: "a", loggedIn: true) }
            try await waitUntil { starts == number }
        }
        try await waitUntil { tracker.pause(); return firstReturned }
        tracker.note(12, playing: "a", loggedIn: true)
        tracker.pause()
        try await waitUntil { reports.count == 2 }
        XCTAssertEqual(reports, ["second", "second"])
    }

    func testBufferingDoesNotResetFailureLimit() {
        let source = Source()
        let state = PlaybackState()
        let queues = QueueCoordinator(source: source, ratings: RatingStore(source: source))
        let events = PlaybackEvents(state: state, queues: queues, streams: StreamStore(source: source),
                                    audioSettings: AudioSettings(), listenTracker: ListenTracker(source: source))
        for expected in [PlaybackRecovery.Action.advance, .advance, .stop] {
            state.start(song, at: 0, requested: Date())
            state.streamReady(file)
            events.audioState(playing: true, buffering: true)
            XCTAssertEqual(events.recovery.action(for: .skip, position: 0, hasUpcoming: true), expected)
        }
        events.audioState(playing: true, buffering: false)
        XCTAssertEqual(events.recovery.action(for: .skip, position: 0, hasUpcoming: true), .advance)
    }

    func testFullStopCancelsVolumeChangesWithoutCallingCompletion() async throws {
        let player = AudioPlayer()
        let initialGain = player.gain
        player.setGain(0.5, smoothly: true)
        var completed = false
        player.fadeOut(over: 0.1) { completed = true }
        player.stop()
        player.stop()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(completed)
        XCTAssertEqual(player.gain, initialGain)
        XCTAssertFalse(player.hasItem)
    }

    func testLastWaiterCancelsWorkAndAllowsRetry() async throws {
        var calls = 0
        var interrupted = false
        let result = file
        let store = StreamStore(source: Source()) { _, _ in
            calls += 1
            if calls == 1 {
                do { try await Task.sleep(for: .seconds(3)) }
                catch { interrupted = true; throw error }
            }
            return result
        }
        let obsolete = Task { try await store.resolve("a") { ("a", nil) } }
        try await waitUntil { calls == 1 }
        obsolete.cancel()
        try await waitUntil { interrupted }
        do {
            _ = try await obsolete.value
            XCTFail("Obsolete selection completed")
        } catch is CancellationError {}
        XCTAssertNil(store.cached("a"))
        _ = try await store.resolve("a") { ("a", nil) }
        XCTAssertEqual(calls, 2)
    }

    func testSharedFetchSurvivesOneCancellation() async throws {
        var calls = 0
        var release = false
        let result = file
        let store = StreamStore(source: Source()) { [self] _, _ in
            calls += 1
            try await waitUntil { release }
            return result
        }
        let first = Task { try await store.resolve("a") { ("a", nil) } }
        try await waitUntil { calls == 1 }
        let second = Task { try await store.resolve("a") { ("a", nil) } }
        await Task.yield()
        first.cancel()
        do {
            _ = try await first.value
            XCTFail("Cancelled waiter returned a stream")
        } catch is CancellationError {}
        try await Task.sleep(for: .milliseconds(40))
        release = true
        let active = try await second.value
        XCTAssertEqual(active.url, file.url)
        XCTAssertEqual(calls, 1)
    }

    func testPlayJoinsCancelledPrefetchAndReusesResult() async throws {
        let result = file
        var calls = 0
        var release = false
        let store = StreamStore(source: Source()) { [self] _, _ in
            calls += 1
            try await waitUntil { release }
            return result
        }
        let prefetch = Task { try await store.resolve("a") { ("b", "a") } }
        try await waitUntil { calls == 1 }
        prefetch.cancel()
        Task { release = true }
        let active = try await store.resolve("a") { ("a", nil) }
        XCTAssertEqual(active.url, file.url)
        do {
            _ = try await prefetch.value
            XCTFail("Cancelled waiter returned a stream")
        } catch is CancellationError {}
        _ = try await store.resolve("a") { ("a", nil) }
        XCTAssertEqual(calls, 1)
    }
}
