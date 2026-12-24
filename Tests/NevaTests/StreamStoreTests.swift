import Foundation
import XCTest
@testable import Neva

final class StreamStoreTests: XCTestCase {
    @MainActor
    private final class Source: PlaybackSource {
        var loggedIn = false
        let streamRoute = StreamRoute(bridge: nil, playerJS: nil, sts: nil, visitorData: nil)

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            throw EngineError.notReady
        }
    }

    private func stream() -> ResolvedStream {
        ResolvedStream(url: URL(string: "https://media.example.invalid/audio")!, headers: [:],
                       label: "AAC", duration: 180, expires: Date().addingTimeInterval(3600))
    }

    @MainActor
    func testCacheReuseExpiryAndQueueChange() async throws {
        let result = stream()
        var calls = 0
        let store = StreamStore(source: Source()) { _, _ in
            calls += 1
            return result
        }
        _ = try await store.resolve("a") { ("a", "b") }
        _ = try await store.resolve("a") { ("a", "b") }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(store.cached("a", now: result.expires))
        _ = try await store.resolve("b") { ("a", "c") }
        XCTAssertNil(store.cached("b"))
        XCTAssertNotNil(store.cached("a"))
        _ = try await store.resolve("c") { ("c", "d") }
        XCTAssertNil(store.cached("a"))
        XCTAssertNotNil(store.cached("c"))
        store.resetAccount()
        XCTAssertNil(store.cached("c"))
    }

    @MainActor
    func testRecoveryOrderAndPrefetchIsolation() async throws {
        let file = stream()
        let store = StreamStore(source: Source()) { _, _ in file }
        var signed = file
        signed.source = "signed"
        signed.playlist = URL(string: "https://media.example.invalid/list")
        store.willPlay(signed)
        _ = try await store.resolve("b") { ("a", "b") }
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .resumeFile)
        signed.playlist = nil
        store.willPlay(signed)
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .useAnonymous)
        let fallback = try await store.resolve("a") { ("a", "b") }
        store.willPlay(fallback)
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .refreshAddress)
        XCTAssertNil(store.cached("a"))
        XCTAssertNotNil(store.cached("b"))
        store.willPlay(file)
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .skip)
        store.beginTrack()
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .refreshAddress)
    }

    @MainActor
    func testExpiredSignedStreamRefreshesBeforeChangingRoute() {
        let store = StreamStore(source: Source())
        var expired = ResolvedStream(url: stream().url, headers: [:], label: "AAC",
                                     duration: 180, expires: .distantPast)
        expired.source = "signed"
        expired.playlist = stream().url
        store.willPlay(expired)
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .refreshAddress)
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .resumeFile)
    }

    @MainActor
    func testWrappedNetworkErrorDoesNotDisableSignedPlayback() {
        let cause = URLError(.networkConnectionLost)
        let wrapped = NSError(domain: "player", code: 1, userInfo: [NSUnderlyingErrorKey: cause])
        XCTAssertTrue(PlaybackRecovery.isTransient(wrapped))
        XCTAssertFalse(PlaybackRecovery.isTransient(URLError(.cancelled)))
        let store = StreamStore(source: Source())
        var signed = stream()
        signed.source = "signed"
        store.willPlay(signed)
        XCTAssertEqual(store.recovery(for: "a", message: "test", networkFailure: true), .refreshAddress)
        XCTAssertEqual(store.recovery(for: "a", message: "test", networkFailure: true), .skip)
        XCTAssertEqual(store.recovery(for: "a", message: "test"), .useAnonymous)
    }

    @MainActor
    func testNetworkRecoveryReusesSameTrack() async throws {
        var calls = 0
        let result = stream()
        let store = StreamStore(source: Source()) { _, _ in
            calls += 1
            if calls == 1 { throw URLError(.networkConnectionLost) }
            return result
        }
        let resolved = try await PlaybackRecovery.resolve {
            try await store.resolve("a") { ("a", nil) }
        }
        XCTAssertEqual(resolved.url, result.url)
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testRetryStopsWhenSelectionChanges() async {
        var calls = 0
        let task = Task {
            try await PlaybackRecovery.resolve {
                calls += 1
                throw URLError(.timedOut)
            }
        }
        while calls == 0 { await Task.yield() }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled retry completed")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(calls, 1)
    }

    @MainActor
    func testAccountChangeDiscardsInFlightResolution() async throws {
        let result = stream()
        var reset: (() -> Void)?
        let store = StreamStore(source: Source()) { _, _ in
            reset?()
            return result
        }
        reset = { [weak store] in store?.resetAccount() }
        do {
            _ = try await store.resolve("a") { ("a", nil) }
            XCTFail("Previous account returned a stream")
        } catch is CancellationError {}
        XCTAssertNil(store.cached("a"))
    }
}
