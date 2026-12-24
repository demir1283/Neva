import Foundation
import XCTest
@testable import Neva

@MainActor
final class SessionIsolationTests: XCTestCase {
    @MainActor
    private final class Bridge: SessionBridge {
        var handle: String?
        var commands: [String] = []
        var beforeReply: (() async -> Void)?

        nonisolated func invalidate() {}
        nonisolated func collectGarbage() {}
        func fetchText(_ url: URL) async throws -> String { throw EngineError.notReady }

        func call(_ name: String, argsJSON: String, priority: RequestGate.Priority) async throws -> String {
            let reply: String
            if name == "account" {
                let info = handle.map { AccountInfo(name: "", handle: $0, photo: nil) }
                reply = String(decoding: try JSONEncoder().encode(info), as: UTF8.self)
            } else {
                commands.append(name)
                reply = "true"
            }
            let action = beforeReply
            beforeReply = nil
            await action?()
            return reply
        }
    }

    /// Drive the real session delegate boundary with isolated stores and no audio device.
    @MainActor
    private final class Stores: SessionDelegate {
        let bridge = Bridge()
        let session: SessionManager
        let defaults: UserDefaults
        let tracker: ListenTracker
        let positions: PlaybackSessionStore
        let hidden: HiddenContentStore
        var inbox: InboxPreferences
        var channels = MusicChannels()
        var resets = 0

        init(defaults: UserDefaults, base: URL) {
            self.defaults = defaults
            session = SessionManager(core: bridge)
            tracker = ListenTracker(source: session)
            positions = PlaybackSessionStore(defaults: defaults)
            hidden = HiddenContentStore(defaults: defaults, base: base)
            inbox = InboxPreferences(.pending, defaults: defaults)
            session.delegate = self
        }

        func connect(_ handle: String?, loggedIn: Bool = true) async {
            bridge.handle = handle
            await session.resolveIdentity(loggedIn: loggedIn, epoch: session.accountEpoch, started: .now)
        }

        func sessionDidReset(signingOut: Bool) {
            resets += 1
            tracker.resetAccount(track: nil)
            hidden.resetAccount()
            activate(.pending)
        }

        func restorePreferences(for scope: AccountScope) async throws {
            try await hidden.activate(scope)
        }

        func sessionDidStart(started: ContinuousClock.Instant) {
            activate(session.scope)
        }

        private func activate(_ scope: AccountScope) {
            positions.activate(scope)
            inbox = InboxPreferences(scope, defaults: defaults)
            channels = MusicChannels.load(for: scope, from: defaults)
        }

        func remember(_ id: String) {
            let item = QueueEntry(index: 0, title: id, subtitle: "", duration: "3:00",
                                  thumbnail: nil, selected: true, videoId: id)
            positions.save(item, position: 42)
            hidden.hide(id, info: nil)
            inbox.markSeen([id])
            channels[id] = true
            channels.save(to: defaults)
            tracker.begin(item, startAt: 40)
            tracker.note(41, playing: id, loggedIn: false)
            tracker.note(42, playing: id, loggedIn: false)
        }
    }

    private func fixture(_ test: (Stores) async throws -> Void) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(directory) }
        let base = URL(fileURLWithPath: String(cString: directory)).appendingPathComponent(suite)
        defer {
            ContentPreferenceStore.flush()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        let stores = Stores(defaults: defaults, base: base)
        try await test(stores)
    }

    func testSwitchWhilePlayingAndReturnToOriginalChannel() async throws {
        try await fixture { s in
            await s.connect("@first")
            s.remember("one")
            await s.connect("@second")
            XCTAssertNil(s.positions.load())
            XCTAssertTrue(s.hidden.hiddenKeys.isEmpty)
            XCTAssertTrue(s.inbox.seen.isEmpty)
            XCTAssertTrue(s.channels.entries.isEmpty)
            s.remember("two")
            await s.connect("@first")
            XCTAssertEqual(s.positions.load()?.song.videoId, "one")
            XCTAssertEqual(s.positions.load()?.position, 42)
            XCTAssertEqual(s.hidden.hiddenKeys, ["one"])
            XCTAssertEqual(s.inbox.seen, ["one"])
            XCTAssertNil(s.channels["two"])
            XCTAssertEqual(s.resets, 2)
        }
    }

    func testGuestAndUnknownChannelCannotPersistOrReplaceOwner() async throws {
        try await fixture { s in
            await s.connect("@first")
            s.remember("one")
            let saved = try XCTUnwrap(s.defaults.data(forKey: MusicChannels.defaultsKey))
            for signedIn in [false, true, true] {
                await s.connect("fallback", loggedIn: signedIn)
                XCTAssertEqual(s.session.scope, signedIn ? .unidentified : .guest)
                XCTAssertTrue(s.channels.entries.isEmpty)
                XCTAssertTrue(s.inbox.seen.isEmpty)
                XCTAssertTrue(s.hidden.hiddenKeys.isEmpty)
                s.remember("temporary")
                XCTAssertNil(s.positions.load())
                XCTAssertEqual(s.channels["temporary"], true)
                XCTAssertEqual(s.defaults.data(forKey: MusicChannels.defaultsKey), saved)
            }
            await s.connect("@second")
            XCTAssertTrue(s.inbox.seen.isEmpty)
            XCTAssertTrue(s.hidden.hiddenKeys.isEmpty)
            await s.connect("@first")
            XCTAssertEqual(s.channels["one"], true)
            XCTAssertNil(s.channels["temporary"])
        }
    }

    func testSameChannelReconnectKeepsInFlightResponse() async throws {
        try await fixture { s in
            await s.connect("@first")
            s.remember("one")
            let id = s.session.sessionID
            s.bridge.beforeReply = { await s.connect("@first") }
            let result = try await s.session.call("lookup", as: Bool.self)
            XCTAssertTrue(result)
            XCTAssertTrue(s.session.sessionID > id)
            XCTAssertEqual(s.resets, 0)
            XCTAssertEqual(s.positions.load()?.position, 42)
            XCTAssertEqual(s.bridge.commands, ["lookup"])
        }
    }

    func testLateResponseRejectedEvenAfterRoundTrip() async throws {
        try await fixture { s in
            await s.connect("@first")
            s.bridge.beforeReply = {
                await s.connect("@second")
                await s.connect("@first")
            }
            do {
                _ = try await s.session.call("lookup", as: Bool.self)
                XCTFail("Accepted an earlier session's reply")
            } catch is CancellationError {}
            XCTAssertEqual(s.resets, 2)
            XCTAssertEqual(s.bridge.commands, ["lookup"])
        }
    }

    func testGuestToMemberStartsWithCleanStores() async throws {
        try await fixture { s in
            await s.connect(nil, loggedIn: false)
            s.remember("guest")
            XCTAssertNil(s.defaults.object(forKey: MusicChannels.defaultsKey))
            await s.connect("@second")
            XCTAssertEqual(s.resets, 1)
            XCTAssertTrue(s.channels.entries.isEmpty)
            XCTAssertTrue(s.hidden.hiddenKeys.isEmpty)
            XCTAssertTrue(s.inbox.seen.isEmpty)
            XCTAssertNil(s.positions.load())
        }
    }

    func testWriteQueuedDuringVerificationOnlyRunsForSameChannel() async throws {
        for next in ["@first", "@second", nil] {
            try await fixture { s in
                await s.connect("@first")
                var pending: Task<Bool, Error>?
                s.bridge.beforeReply = {
                    // Hold the identity response until the write enters the session gate.
                    await withCheckedContinuation { entered in
                        pending = Task { @MainActor in
                            entered.resume()
                            return try await s.session.call("write", as: Bool.self)
                        }
                    }
                    XCTAssertTrue(s.bridge.commands.isEmpty)
                }
                await s.connect(next)
                let write = try XCTUnwrap(pending)
                do {
                    let result = try await write.value
                    XCTAssertTrue(result)
                    XCTAssertEqual(next, "@first")
                } catch is CancellationError {
                    XCTAssertFalse(next == "@first")
                }
                XCTAssertEqual(s.bridge.commands, next == "@first" ? ["write"] : [])
            }
        }
    }

    func testFailedVerificationInvalidatesPendingWork() async throws {
        try await fixture { s in
            await s.connect("@first")
            s.remember("one")
            let origin = AccountTask { s.session.accountEpoch }
            await s.connect(nil)
            XCTAssertFalse(origin.isCurrent)
            XCTAssertFalse(s.session.booted)
            XCTAssertNotNil(s.session.loadError)
            XCTAssertEqual(s.session.scope, .pending)
            XCTAssertNil(s.positions.load())
            XCTAssertTrue(s.inbox.seen.isEmpty)
            XCTAssertTrue(s.channels.entries.isEmpty)
            do {
                _ = try await s.session.call("write", as: Bool.self)
                XCTFail("Command passed a failed identity check")
            } catch EngineError.notReady {}
            XCTAssertTrue(s.bridge.commands.isEmpty)
        }
    }
}
