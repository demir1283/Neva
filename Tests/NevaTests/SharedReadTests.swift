import Foundation
import XCTest
@testable import Neva

@MainActor
final class SharedReadTests: XCTestCase {
    @MainActor
    private final class Gate {
        var open = false
        var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if !open { await withCheckedContinuation { waiting.append($0) } }
        }

        func release() {
            open = true
            for waiter in waiting { waiter.resume() }
            waiting.removeAll()
        }
    }

    @MainActor
    private final class Source: CommandSource {
        let gate = Gate()
        var calls: [String] = []
        var channels: [String] = []
        var cancelled: [String] = []
        var fail = false
        var busy = false

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            calls.append(name)
            let index = calls.count
            let ids = args["ids"] as? [String] ?? []
            channels += ids
            await withTaskCancellationHandler {
                await gate.wait()
            } onCancel: {
                Task { @MainActor in self.cancelled.append(ids.first ?? name) }
            }
            if fail { throw EngineError.badResult }
            let data: Data
            switch name {
            case "channelPhotos" where busy:
                data = Data(#"{"_busy":"3"}"#.utf8)
            case "channelPhotos":
                data = try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: ids.map { ($0, "url-\($0)") }))
            case "subscriptions":
                data = Data("[]".utf8)
            case "ytSubscriptions":
                data = Data(#"{"items":[],"musicOnly":true}"#.utf8)
            default:
                let page = BrowsePage(header: nil, chips: [], sections: [], continuation: String(index))
                data = try JSONEncoder().encode(page)
            }
            return try JSONDecoder().decode(type, from: data)
        }
    }

    /// The caller resumes on the main actor after the operation first suspends.
    private func start<T: Sendable>(_ operation: @escaping @MainActor () async throws -> T) async -> Task<T, Error> {
        var task: Task<T, Error>!
        await withCheckedContinuation { entered in
            task = Task { @MainActor in
                entered.resume()
                return try await operation()
            }
        }
        return task
    }

    private func cancelled<T>(_ task: Task<T, Error>) async throws {
        do {
            _ = try await task.value
            XCTFail("Cancelled read returned a result")
        } catch is CancellationError {}
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(condition())
    }

    private let local = CatalogStore.Page.browse("FEmusic_new_releases", params: nil, region: nil)

    func testPageLoadReasonsAndVisibility() throws {
        func key(_ session: Int = 1, visible: Bool = true, page: String = "A",
                 refresh: Int = 0, retry: Int = 0, revision: Int = 0) -> PageLoadKey? {
            PageLoadKey(session: session, visible: visible, page: page, refresh: refresh,
                        retry: retry, revision: revision)
        }
        let first = try XCTUnwrap(key())
        XCTAssertNil(key(0))
        XCTAssertNil(key(visible: false, refresh: 2, revision: 3))
        XCTAssertFalse(first.forcesRead(after: nil))
        XCTAssertFalse(first.forcesRead(after: first))
        XCTAssertFalse(try XCTUnwrap(key(2, refresh: 1)).forcesRead(after: first))
        XCTAssertFalse(try XCTUnwrap(key(page: "B", refresh: 1)).forcesRead(after: first))
        for changed in [key(refresh: 1), key(retry: 1), key(revision: 1)] {
            let next = try XCTUnwrap(changed)
            XCTAssertTrue(next.forcesRead(after: first))
            XCTAssertFalse(next.forcesRead(after: next))
        }
    }

    func testEightExpiredPageReadersShareOneRefresh() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let cache = PageCache { 0 }
        cache.store("old", for: "A", lifetime: 0)
        XCTAssertFalse(cache.isFresh("A"))
        XCTAssertNotNil(cache.value("A", as: String.self))
        let key = try XCTUnwrap(PageLoadKey(session: 1, visible: true, page: "A", refresh: 1, retry: 0))
        var tasks: [Task<BrowsePage, Error>] = []
        for _ in 0..<8 {
            tasks.append(await start { [local] in
                try await store.page(local, force: key.forcesRead(after: key))
            })
        }
        source.gate.release()
        for task in tasks {
            let page = try await task.value
            XCTAssertEqual(page.continuation, "1")
        }
        XCTAssertEqual(source.calls, ["browse"])
        XCTAssertTrue(source.cancelled.isEmpty)
    }

    func testSupplementaryReadsUndoOnlyUnfinishedRequests() async {
        let jobs = PageReadTasks()
        let account = AccountTask { 1 }
        let gate = Gate()
        var completed = false
        var waiting = false
        var undos = 0
        var delivered = false
        var finished = false
        jobs.start(account, undo: { undos += 100 }) { _ in completed = true }
        jobs.start(account, undo: { undos += 1 }) { current in
            waiting = true
            await gate.wait()
            delivered = current.isCurrent
            finished = true
        }
        await waitUntil { completed && waiting }
        jobs.cancel()
        jobs.cancel()
        gate.release()
        await waitUntil { finished }
        XCTAssertFalse(delivered)
        XCTAssertEqual(undos, 1)
    }

    func testHiddenLastReaderCancelsAndCanReopen() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let first = await start { [local] in try await store.page(local) }
        await waitUntil { source.calls.count == 1 }
        first.cancel()
        try await cancelled(first)
        await waitUntil { source.cancelled.count == 1 }
        source.gate.release()
        let reopened = try await store.page(local)
        XCTAssertEqual(reopened.continuation, "2")
    }

    func testSearchSharesOnlyMatchingQueriesAndFilters() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let requests: [CatalogStore.Page] = [
            .search("first", params: "a"), .search("first", params: "a"),
            .search("first", params: "b"), .search("second", params: "a"),
            .search("first", params: nil)
        ]
        var jobs: [Task<BrowsePage, Error>] = []
        for request in requests { jobs.append(await start { try await store.page(request) }) }
        await waitUntil { source.calls.count == 4 }
        jobs[0].cancel()
        try await cancelled(jobs[0])
        source.gate.release()
        for job in jobs.dropFirst() { _ = try await job.value }
        XCTAssertEqual(source.calls, Array(repeating: "search", count: 4))
        XCTAssertTrue(source.cancelled.isEmpty)
        source.gate.open = false
        let pending = await start { try await store.page(.search("first", params: nil)) }
        await waitUntil { source.calls.count == 5 }
        store.clear()
        source.gate.release()
        try await cancelled(pending)
    }

    func testThreeReadersShareOnlyIdenticalRequests() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let requests: [CatalogStore.Page] = [
            local, local, local,
            .browse("FEmusic_new_releases", params: nil, region: "US"),
            .browse("FEmusic_new_releases", params: "more", region: nil),
            .browse("UCartist", params: nil, region: nil),
            .globalCharts, .globalCharts
        ]
        var jobs: [Task<BrowsePage, Error>] = []
        for request in requests { jobs.append(await start { try await store.page(request) }) }
        source.gate.release()
        var results: [String] = []
        for job in jobs {
            let page = try await job.value
            results.append(try XCTUnwrap(page.continuation))
        }
        XCTAssertEqual(Set(results.prefix(3)).count, 1)
        XCTAssertEqual(Set(results.suffix(2)).count, 1)
        XCTAssertEqual(Set(results).count, 5)
        XCTAssertEqual(source.calls.count, 5)
        _ = try await store.page(local)
        XCTAssertEqual(source.calls.count, 6)
    }

    func testCancelledWaiterLeavesOtherReaderRunning() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let first = await start { [local] in try await store.page(local) }
        let other = await start { [local] in try await store.page(local) }
        first.cancel()
        try await cancelled(first)
        source.gate.release()
        _ = try await other.value
        XCTAssertEqual(source.calls, ["browse"])
    }

    func testForceReplacesPendingReplyAndResetRejectsOldWaiters() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let old = await start { [local] in try await store.page(local) }
        await waitUntil { !source.calls.isEmpty }
        let fresh = await start { [local] in try await store.page(local, force: true) }
        source.gate.release()
        let refreshed = try await fresh.value
        let previous = try await old.value
        XCTAssertEqual(previous.continuation, "2")
        XCTAssertEqual(refreshed.continuation, "2")

        source.gate.open = false
        let a = await start { [local] in try await store.page(local) }
        let b = await start { [local] in try await store.page(local) }
        store.clear()
        source.gate.release()
        try await cancelled(a)
        try await cancelled(b)
        _ = try await store.page(local)
    }

    func testSharedFailureDoesNotPreventRetry() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        source.fail = true
        let a = await start { try await store.subscribedArtists() }
        let b = await start { try await store.subscribedArtists() }
        source.gate.release()
        for job in [a, b] {
            do {
                _ = try await job.value
                XCTFail("Failed read succeeded")
            } catch EngineError.badResult {}
        }
        source.fail = false
        _ = try await store.subscribedArtists()
        XCTAssertEqual(source.calls, ["subscriptions", "subscriptions"])
    }

    func testOverlappingPhotoBatchesOnlyReadMissingChannels() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let ids = (0..<50).map { "UC\($0)" }
        let first = await start { await store.channelPhotos(Array(ids.prefix(40)), retry: false) }
        let second = await start { await store.channelPhotos(Array(ids.suffix(30)), retry: false) }
        source.gate.release()
        let a = try await first.value
        let b = try await second.value
        XCTAssertEqual(Set(a.keys), Set(ids.prefix(40)))
        XCTAssertEqual(Set(b.keys), Set(ids.suffix(30)))
        XCTAssertEqual(source.channels.sorted(), ids.sorted())
        XCTAssertEqual(source.calls.count, 3)
        _ = await store.channelPhotos(ids)
        XCTAssertEqual(source.channels.count, 50)
    }

    func testCancellingPhotoReaderOnlyStopsUnsharedBatches() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let one = await start { await store.channelPhotos(["UC1"], retry: false) }
        let other = await start { await store.channelPhotos(["UC1", "UC2"], retry: false) }
        await waitUntil { source.calls.count == 2 }
        other.cancel()
        await waitUntil { source.cancelled.count == 1 }
        source.gate.release()
        let remaining = try await one.value
        let discarded = try await other.value
        XCTAssertEqual(source.cancelled, ["UC2"])
        XCTAssertTrue(discarded.isEmpty)
        XCTAssertEqual(remaining, ["UC1": "url-UC1"])
        _ = await store.channelPhotos(["UC1", "UC2"], retry: false)
        XCTAssertEqual(source.channels.sorted(), ["UC1", "UC2", "UC2"])
    }

    func testRefusedPhotosRestTheHomePageOnly() async throws {
        let source = Source()
        source.gate.release()
        source.busy = true
        let store = CatalogStore(source: source)
        let refused = await store.channelPhotos(["UC1"], retry: false)
        XCTAssertTrue(refused.isEmpty)
        XCTAssertFalse(store.hasNoPhoto("UC1"))
        source.busy = false
        let resting = await store.channelPhotos(["UC1"], retry: false)
        XCTAssertTrue(resting.isEmpty)
        XCTAssertEqual(source.calls.count, 1)
        let page = await store.channelPhotos(["UC1"])
        XCTAssertEqual(page, ["UC1": "url-UC1"])
        store.clear()
        _ = await store.channelPhotos(["UC2"], retry: false)
        XCTAssertEqual(source.channels, ["UC1", "UC1", "UC2"])
    }

    func testPhotoReplyAfterResetCannotRefillCache() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let old = await start { await store.channelPhotos(["UC1"], retry: false) }
        await waitUntil { source.calls.count == 1 }
        store.clear()
        source.gate.release()
        let discarded = try await old.value
        XCTAssertTrue(discarded.isEmpty)
        _ = await store.channelPhotos(["UC1"], retry: false)
        XCTAssertEqual(source.channels, ["UC1", "UC1"])
    }

    func testUploadsSharedAndLastReaderCancelsWork() async throws {
        let source = Source()
        let store = CatalogStore(source: source)
        let first = await start { try await store.youtubeSubscriptions() }
        let second = await start { try await store.youtubeSubscriptions() }
        await waitUntil { source.calls.count == 1 }
        first.cancel()
        try await cancelled(first)
        XCTAssertTrue(source.cancelled.isEmpty)
        second.cancel()
        try await cancelled(second)
        await waitUntil { !source.cancelled.isEmpty }
        source.gate.release()
        XCTAssertEqual(source.cancelled, ["ytSubscriptions"])
        _ = try await store.youtubeSubscriptions()
        XCTAssertEqual(source.calls, ["ytSubscriptions", "ytSubscriptions"])
    }

    @MainActor
    private final class DurationSource: CommandSource {
        enum Mode { case ok, null, omit, fail }
        var gate = Gate()
        var mode: Mode = .ok
        var calls: [String] = []
        var active = 0
        var maxActive = 0

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            let ids = args["videoIds"] as? [String] ?? []
            calls += ids
            active += 1
            if active > maxActive { maxActive = active }
            defer { active -= 1 }
            await gate.wait()
            try Task.checkCancellation()
            if mode == .fail { throw EngineError.badResult }
            var out: [String: String?] = [:]
            for id in ids {
                switch mode {
                case .ok: out[id] = "4:12"
                case .null: out[id] = .some(nil)
                case .omit, .fail: break
                }
            }
            let data = try JSONEncoder().encode(out)
            return try JSONDecoder().decode(type, from: data)
        }
    }

    func testVideoDurationSharesSameVideoAndWarmCacheMakesNoCalls() async {
        let source = DurationSource()
        let store = CatalogStore(source: source, videoDurationConcurrency: 2)
        let a = await start { await store.videoDuration("vidA") }
        let b = await start { await store.videoDuration("vidA") }
        await waitUntil { source.calls.count == 1 }
        a.cancel()
        _ = try? await a.value
        source.gate.release()
        let got = try? await b.value
        XCTAssertEqual(got ?? nil, "4:12")
        XCTAssertEqual(source.calls, ["vidA"])
        XCTAssertEqual(store.cachedVideoDuration("vidA"), "4:12")
        let warm = await store.videoDuration("vidA")
        XCTAssertEqual(warm, "4:12")
        XCTAssertEqual(source.calls, ["vidA"])
    }

    func testVideoDurationLimitsConcurrencyAndCancelsQueuedWithoutLeakingSlots() async {
        let source = DurationSource()
        let store = CatalogStore(source: source, videoDurationConcurrency: 2)
        let ids = ["v1", "v2", "v3", "v4", "v5"]
        var tasks: [Task<String?, Error>] = []
        for id in ids { tasks.append(await start { await store.videoDuration(id) }) }
        await waitUntil { source.active == 2 }
        XCTAssertEqual(source.calls.count, 2)
        XCTAssertEqual(source.maxActive, 2)
        // Cancel the 3 queued tasks before they ever enter DurationSource.call.
        for t in tasks.dropFirst(2) { t.cancel() }
        for t in tasks.dropFirst(2) { _ = try? await t.value }
        source.gate.release()
        for t in tasks.prefix(2) {
            let val = try? await t.value
            XCTAssertEqual(val ?? nil, "4:12")
        }
        XCTAssertEqual(source.calls.count, 2)
        // Verify no slots were leaked: two new videos still run concurrently.
        source.gate = Gate()
        let n1 = await start { await store.videoDuration("v6") }
        let n2 = await start { await store.videoDuration("v7") }
        await waitUntil { source.active == 2 }
        source.gate.release()
        _ = try? await n1.value
        _ = try? await n2.value
        XCTAssertEqual(source.maxActive, 2)
    }

    func testVideoDurationCachesConfirmedMissingButRetriesErrorsAndOmissions() async {
        let source = DurationSource()
        source.gate.open = true
        let store = CatalogStore(source: source, videoDurationConcurrency: 2)

        source.mode = .null
        let null1 = await store.videoDuration("missing")
        let null2 = await store.videoDuration("missing")
        XCTAssertNil(null1)
        XCTAssertNil(null2)
        XCTAssertEqual(source.calls, ["missing"])

        source.calls.removeAll()
        source.mode = .omit
        _ = await store.videoDuration("omitted")
        _ = await store.videoDuration("omitted")
        XCTAssertEqual(source.calls, ["omitted", "omitted"])

        source.calls.removeAll()
        source.mode = .fail
        _ = await store.videoDuration("errored")
        _ = await store.videoDuration("errored")
        XCTAssertEqual(source.calls, ["errored", "errored"])
    }

    func testVideoDurationAccountSwitchRejectsStaleReplies() async {
        let source = DurationSource()
        let store = CatalogStore(source: source, videoDurationConcurrency: 2)
        let old = await start { await store.videoDuration("iso") }
        await waitUntil { source.calls.count == 1 }
        store.clear() // A -> B
        store.clear() // B -> A
        source.gate.release()
        let stale = try? await old.value
        XCTAssertNil(stale ?? nil)
        XCTAssertNil(store.cachedVideoDuration("iso"))
    }
}
