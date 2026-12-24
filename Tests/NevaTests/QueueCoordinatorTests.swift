import Foundation
import XCTest
@testable import Neva

final class QueueCoordinatorTests: XCTestCase {
    @MainActor
    private final class Source: CommandSource {
        var requests: [String] = []
        var pages: [WatchQueue] = []
        var beforeReply: (() -> Void)?
        var failures = 0

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            requests.append(args["token"] as? String ?? name)
            if failures > 0 {
                failures -= 1
                throw EngineError.notReady
            }
            guard !pages.isEmpty else { throw EngineError.notReady }
            let page = pages.removeFirst()
            let action = beforeReply
            beforeReply = nil
            action?()
            return try JSONDecoder().decode(type, from: JSONEncoder().encode(page))
        }

        func coordinator() -> QueueCoordinator {
            let defaults = UserDefaults(suiteName: UUID().uuidString)!
            return QueueCoordinator(source: self, ratings: RatingStore(source: self, defaults: defaults))
        }
    }

    @MainActor
    private final class Host: QueueHost {
        var track: TrackInfo? = TrackInfo(videoId: "a", title: "a", artist: "", album: "",
                                          artwork: nil, duration: 180, links: [])
        var repeatMode = RepeatMode.off
        var hasAudioItem = true
        var canBufferNext = true
        var resolved: [String] = []
        var beforeStream: (() -> Void)?
        var prepared: [String] = []
        var onReady: (() -> Void)?

        func stream(for videoId: String) async throws -> ResolvedStream {
            resolved.append(videoId)
            let action = beforeStream
            beforeStream = nil
            action?()
            return ResolvedStream(url: URL(string: "https://media.example.invalid/audio")!,
                                  headers: [:], label: videoId, duration: 180, expires: .distantFuture)
        }

        func prepareNext(_ stream: ResolvedStream) {
            prepared.append(stream.label)
            onReady?()
        }

        func discardNext() {}
        func publishQueue() {}
    }

    private func page(_ ids: [String], next: String? = nil) -> WatchQueue {
        let items = ids.map { id in
            QueueEntry(index: 0, title: id, subtitle: "", duration: "3:00", thumbnail: nil,
                       selected: false, videoId: id, like: id == "blocked" ? .dislike : nil)
        }
        return WatchQueue(items: items, current: 0, continuation: next)
    }

    private func item(_ title: String, videoId: String) -> MediaItem {
        MediaItem(uid: videoId, kind: .song, title: title, subtitle: "", thumbnail: nil, videoId: videoId,
                  browseId: nil, params: nil, playlistId: nil, artists: [], album: nil, duration: nil,
                  explicit: false, play: nil, wide: false, color: nil)
    }

    @MainActor
    func testHistoryThresholdRewindAndCancellation() async {
        let source = Source()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defer { defaults.removeObject(forKey: "curateRadio") }
        let queues = QueueCoordinator(source: source, ratings: RatingStore(source: source, defaults: defaults),
                                      defaults: defaults)
        let rows = page((0..<550).map { String($0) }).items
        queues.install(WatchQueue(items: rows, current: 549, continuation: nil))
        XCTAssertEqual(queues.history.count, 0)
        queues.install(WatchQueue(items: rows, current: 500, continuation: nil, radio: true))
        XCTAssertEqual(queues.history.count, 0)
        queues.select(501)
        XCTAssertEqual(queues.history.count, 25)
        queues.discardHistoryIndex()
        await Task.yield()
        XCTAssertEqual(queues.history.count, 0)
        queues.select(549)
        for _ in 0..<1000 {
            if queues.history.count == 549 { break }
            await Task.yield()
        }
        XCTAssertEqual(queues.history.count, 549)
        queues.select(510)
        XCTAssertFalse(queues.history.ids.contains("530"))
        XCTAssertTrue(queues.removeFromQueue(index: 530))
        defaults.set(false, forKey: "curateRadio")
        queues.refreshHistoryIndex()
        XCTAssertEqual(queues.history.count, 0)
        defaults.set(true, forKey: "curateRadio")
        queues.refreshHistoryIndex()
        XCTAssertEqual(queues.history.count, 25)
        queues.resetAccount()
        await Task.yield()
        XCTAssertEqual(queues.history.count, 0)
    }

    func testPartialAndFullHistoryMatchUnindexedRadio() {
        func row(_ id: String, _ title: String, _ duration: String = "3:00") -> QueueEntry {
            QueueEntry(index: 0, title: title, subtitle: "Artist", duration: duration,
                       thumbnail: nil, selected: false, videoId: id)
        }
        var original = QueueStore()
        original.replaceItems([row("a", "One"), row("b", "Mix", "20:00"), row("c", "Three"), row("d", "Now")])
        original.isRadio = true
        original.index = 3
        original.enqueue([row("manual", "Added")], next: true)
        let incoming = [row("a", "Other"), row("b", "Different"), row("copy", "One (Lyrics)"),
                        row("short", "Mix"), row("set", "One", "30:00"), row("again", "Three"),
                        row("current", "Now"), row("duplicate", "Added"), row("new", "New")]
        var history = QueueCurator.History()
        for i in 0...original.index {
            var queue = original
            queue.appendUpcoming(incoming, disliked: [], curate: true, history: history)
            XCTAssertEqual(queue.items.compactMap(\.videoId),
                           ["a", "b", "c", "d", "manual", "short", "set", "new"])
            history.add(original.items[i])
        }
    }

    @MainActor
    func testRestoredPositionCannotLandOnAnotherSong() {
        let queues = Source().coordinator()
        let saved = page(["saved"]).items[0]
        queues.restore(saved, from: page(["other"], next: "unrelated"))
        XCTAssertEqual(queues.store.items, [saved])
        XCTAssertNil(queues.store.continuation)
        queues.restore(saved, from: page(["other", "saved"]))
        XCTAssertEqual(queues.store.index, 1)
    }

    @MainActor
    func testManualRowsDiscardedAfterSwitchOrClear() async {
        for reset in [true, false] {
            let source = Source()
            let queues = source.coordinator()
            queues.install(page(["playing"]))
            source.pages = [page(["old"], next: "next"), page(["other"])]
            source.beforeReply = {
                if reset { queues.resetAccount() }
                else { XCTAssertTrue(queues.clearUpcoming()) }
            }
            let rows = await queues.queueRows(endpoint: "list")
            XCTAssertTrue(rows.isEmpty)
            XCTAssertEqual(source.requests, ["watchQueue"])
        }
    }

    @MainActor
    func testManualRowsDropPartialResultDuringContinuation() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["playing"]))
        source.pages = [page(["first"], next: "more"), page(["second"])]
        let replacement = page(["new"])
        source.beforeReply = {
            source.beforeReply = { queues.install(replacement) }
        }
        let rows = await queues.queueRows(endpoint: "list")
        XCTAssertTrue(rows.isEmpty)
        XCTAssertEqual(queues.store.items.first?.videoId, "new")
        XCTAssertEqual(source.requests, ["watchQueue", "more"])
    }

    @MainActor
    func testContinuationBeforeRadioAndRepeatedTokenStopsPaging() async throws {
        let source = Source()
        let queues = source.coordinator()
        source.pages = [page(["a"], next: "first"), page(["blocked"], next: "second"),
                        page(["b"], next: "second")]
        let initial = try await queues.load(endpoint: "list")
        queues.install(initial)
        await queues.ensureUpcoming()
        XCTAssertEqual(source.requests, ["watchQueue", "first", "second"])
        XCTAssertEqual(queues.nextID, "b")
        XCTAssertNil(queues.store.continuation)
    }

    @MainActor
    func testLongQueueSharesRequestsAndKeepsOrderIntoRadio() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["0"], next: "1"))
        for number in 1...100 {
            let start = (number - 1) * 100 + 1
            let rows = (start..<(start + 100)).map(String.init)
            source.pages.append(page(rows, next: number == 100 ? nil : String(number + 1)))
        }
        for _ in 1...100 {
            let calls = (0..<10).map { _ in Task { await queues.loadMoreQueue() } }
            for call in calls { await call.value }
        }
        XCTAssertEqual(source.requests, (1...100).map(String.init))
        XCTAssertEqual(queues.store.items.compactMap(\.videoId), (0...10_000).map(String.init))
        queues.select(10_000)
        source.pages = [page(["999", "10000", "new", "new"])]
        await queues.ensureUpcoming()
        XCTAssertEqual(queues.store.panelRows.compactMap(\.videoId), ["10000", "new"])
    }

    @MainActor
    func testRetrySharesOneReadAndDoesNotSkipIntoRadio() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["a"], next: "cursor"))
        source.failures = 1
        source.pages = [page(["b"])]
        let first = Task { await queues.ensureUpcoming() }
        await queues.ensureUpcoming()
        await first.value
        XCTAssertEqual(source.requests, ["cursor", "cursor"])
        XCTAssertEqual(queues.store.items.compactMap(\.videoId), ["a", "b"])
        XCTAssertFalse(queues.store.isRadio)
    }

    @MainActor
    func testExhaustedRetryKeepsCursorUntilNextCall() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["a"], next: "cursor"))
        source.failures = 2
        source.pages = [page(["b"])]
        await queues.ensureUpcoming()
        XCTAssertEqual(source.requests, ["cursor", "cursor"])
        XCTAssertEqual(queues.store.continuation, "cursor")
        await queues.ensureUpcoming()
        XCTAssertEqual(queues.nextID, "b")
        XCTAssertEqual(source.requests, ["cursor", "cursor", "cursor"])
    }

    @MainActor
    func testEmptyPageCycleAndManualDuplicates() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["a"], next: "first"))
        source.pages = [page([], next: "second"), page(["b"], next: "first")]
        await queues.loadMoreQueue()
        XCTAssertNil(queues.store.continuation)
        XCTAssertEqual(queues.nextID, "b")
        XCTAssertTrue(queues.enqueue(page(["b"]).items, next: true))
        XCTAssertEqual(queues.store.items.compactMap(\.videoId), ["a", "b", "b"])
    }

    @MainActor
    func testSharedRadioFollowsFilteredSeed() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["a"]))
        source.pages = [page(["a", "blocked"], next: "second"), page(["b", "b"])]
        let first = Task { await queues.ensureUpcoming() }
        await queues.ensureUpcoming()
        await first.value
        XCTAssertEqual(source.requests, ["watchQueue", "second"])
        XCTAssertEqual(queues.store.items.compactMap(\.videoId), ["a", "b"])
    }

    @MainActor
    func testRadioResponseAfterReplacementIsIgnored() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["a"]))
        source.pages = [page(["b"], next: "old")]
        let replacement = page(["a"], next: "new")
        source.beforeReply = { queues.install(replacement) }
        await queues.ensureUpcoming()
        XCTAssertEqual(queues.store.continuation, "new")
        XCTAssertNil(queues.nextID)
    }

    @MainActor
    func testClearDiscardsLatePageAndSuppressesRadio() async {
        let source = Source()
        let queues = source.coordinator()
        queues.install(page(["a"], next: "pending"))
        source.pages = [page(["b"])]
        source.beforeReply = { XCTAssertTrue(queues.clearUpcoming()) }
        await queues.ensureUpcoming()
        await queues.ensureUpcoming()
        XCTAssertEqual(source.requests, ["pending"])
        XCTAssertNil(queues.nextID)
        XCTAssertTrue(queues.store.upNextCleared)
    }

    @MainActor
    func testRadioRespectsRepeatAndSkipsKnownAndDislikedTracks() async {
        let source = Source()
        let queues = source.coordinator()
        let host = Host()
        queues.host = host
        queues.install(page(["a"]))
        source.pages = [page(["a", "blocked", "b"], next: "more")]
        host.repeatMode = .all
        await queues.ensureUpcoming()
        XCTAssertTrue(source.requests.isEmpty)
        host.repeatMode = .off
        await queues.ensureUpcoming()
        XCTAssertTrue(queues.store.isRadio)
        XCTAssertEqual(queues.store.items.compactMap(\.videoId), ["a", "b"])
        XCTAssertEqual(queues.store.continuation, "more")
    }

    @MainActor
    func testLateSuccessorIsPreparedFromPageAndRadio() async {
        for token: String? in ["next", nil] {
            let source = Source()
            let queues = source.coordinator()
            let host = Host()
            queues.host = host
            queues.install(page(["a"], next: token))
            source.pages = [page(["b"])]
            let ready = expectation(description: "Late next track prepared")
            host.onReady = { ready.fulfill() }
            queues.afterStart("a", now: .now - .seconds(4))
            await fulfillment(of: [ready], timeout: 5)
            XCTAssertEqual(host.prepared, ["b"])
            XCTAssertEqual(source.requests, [token ?? "watchQueue"])
        }
    }

    @MainActor
    func testStandbyDeadlineAndRapidRestart() async {
        let queues = Source().coordinator()
        let host = Host()
        queues.host = host
        queues.install(page(["a", "b", "c", "d"]))
        let t = ContinuousClock.now + .seconds(10)
        for (offset, delay) in [(0, 1000), (500, 3000)] {
            let start = t + .milliseconds(offset)
            let resolved = expectation(description: "Successor resolved")
            host.beforeStream = { resolved.fulfill() }
            queues.afterStart("a", now: start)
            await fulfillment(of: [resolved], timeout: 2)
            queues.prepareIfDue(now: start + .milliseconds(delay - 1))
            XCTAssertTrue(host.prepared.isEmpty)
            queues.prepareIfDue(now: start + .milliseconds(delay))
            queues.prepareIfDue(now: start + .seconds(5))
            XCTAssertEqual(host.prepared, ["b"])
            host.prepared.removeAll()
        }
    }

    @MainActor
    func testPausedStandbyWaitsAndResetDropsPendingStream() async {
        for reset in [false, true] {
            let queues = Source().coordinator()
            let host = Host()
            queues.host = host
            host.canBufferNext = false
            queues.install(page(["a", "b", "c", "d"]))
            let resolved = expectation(description: "Resolved while paused")
            host.beforeStream = { resolved.fulfill() }
            queues.afterStart("a", now: .now - .seconds(4))
            await fulfillment(of: [resolved], timeout: 2)
            XCTAssertTrue(host.prepared.isEmpty)
            if reset { queues.resetAccount() }
            host.canBufferNext = true
            queues.prepareIfDue()
            XCTAssertEqual(host.prepared, reset ? [] : ["b"])
        }
    }

    @MainActor
    func testLeavingRepeatOneRestartsPreparation() async {
        let queues = Source().coordinator()
        let host = Host()
        queues.host = host
        queues.install(page(["a", "b", "c", "d"]))
        host.repeatMode = .one
        queues.afterStart("a", now: .now - .seconds(4))
        await Task.yield()
        XCTAssertTrue(host.resolved.isEmpty)
        let ready = expectation(description: "Standby after repeat")
        host.onReady = { ready.fulfill() }
        host.repeatMode = .off
        queues.repeatChanged(from: .one)
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertEqual(host.prepared, ["b"])
    }

    @MainActor
    func testQueueEditReplacesPendingPreparation() async {
        let source = Source()
        let queues = source.coordinator()
        let host = Host()
        queues.host = host
        queues.install(page(["a", "b"]))
        let ready = expectation(description: "New next track prepared")
        host.onReady = { ready.fulfill() }
        host.beforeStream = { XCTAssertTrue(queues.removeFromQueue(index: 1)) }
        XCTAssertTrue(queues.enqueue(page(["c"]).items, next: true))
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertEqual(host.prepared, ["b"])
    }

    @MainActor
    func testInstallPrefersSeedMatchOverWrongQueueCurrent() {
        let queues = Source().coordinator()
        let direct = item("Track 3", videoId: "track3")
        queues.install(WatchQueue(items: page(["track1", "track2", "track3"]).items, current: 0, continuation: nil), seed: direct)
        XCTAssertEqual(queues.store.index, 2)
        XCTAssertEqual(queues.store.items[queues.store.index].videoId, "track3")

        let altItem = QueueEntry(index: 2, title: "Audio", subtitle: "Artist", duration: "3:00",
                                 thumbnail: nil, selected: false, videoId: "audio3",
                                 alt: [QueueEntry(index: 2, title: "Video", subtitle: "Artist", duration: "3:11",
                                                  thumbnail: nil, selected: false, videoId: "video3")])
        let rows = [page(["track1"]).items[0], page(["track2"]).items[0], altItem]
        let videoSeed = item("Video", videoId: "video3")
        queues.install(WatchQueue(items: rows, current: 0, continuation: nil), seed: videoSeed)
        XCTAssertEqual(queues.store.index, 2)
        XCTAssertEqual(queues.store.items[queues.store.index].videoId, "audio3")
    }

    @MainActor
    func testInstallShuffleWithoutSeedRandomizesEntireQueue() {
        let queues = Source().coordinator()
        let ids = (0..<20).map { "t\($0)" }
        var changedOrder = false
        var changedFirst = false
        for _ in 0..<10 {
            queues.install(page(ids), seed: nil, shuffle: true)
            let result = queues.store.items.compactMap(\.videoId)
            XCTAssertEqual(queues.store.index, 0)
            XCTAssertEqual(Set(result), Set(ids))
            if result != ids { changedOrder = true }
            if result.first != ids.first { changedFirst = true }
        }
        XCTAssertTrue(changedOrder)
        XCTAssertTrue(changedFirst)
    }
}
