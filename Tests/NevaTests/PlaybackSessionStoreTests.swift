import Foundation
import XCTest
@testable import Neva

final class PlaybackSessionStoreTests: XCTestCase {
    private func song(_ id: String) -> QueueEntry {
        QueueEntry(index: 0, title: id, subtitle: "", duration: "3:00", thumbnail: nil, selected: false, videoId: id)
    }

    private func history(_ title: String, id: String = "other") -> BrowsePage {
        let item = MediaItem(uid: id, kind: .song, title: id, subtitle: "", thumbnail: nil, videoId: id,
                             browseId: nil, params: nil, playlistId: nil, artists: [], album: nil, duration: nil,
                             explicit: false, play: nil, wide: false, color: nil)
        let shelf = Shelf(id: "history", title: title, strapline: nil, layout: .list, items: [item],
                          more: nil, continuation: nil, top: nil)
        return BrowsePage(header: nil, chips: [], sections: [shelf], continuation: nil)
    }

    @MainActor
    func testSaveIntervalAndAccountSwitch() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSessionStore(defaults: defaults)
        let a = AccountScope(loggedIn: true, handle: "@first")
        let b = AccountScope(loggedIn: true, handle: "@second")
        store.activate(a)
        let now = Date(timeIntervalSinceReferenceDate: 123456789)
        store.save(song("local"), position: 42.5, at: now)
        let saved = try XCTUnwrap(store.load())
        XCTAssertEqual(saved.song, song("local"))
        XCTAssertEqual(saved.position, 42.5)
        XCTAssertEqual(saved.savedAt, now)
        XCTAssertFalse(store.shouldSave(at: now.addingTimeInterval(15)))
        XCTAssertTrue(store.shouldSave(at: now.addingTimeInterval(16)))
        store.activate(a)
        XCTAssertFalse(store.shouldSave(at: now))
        for scope in [AccountScope.pending, .guest, .unidentified] {
            store.activate(scope)
            store.save(song("ignored"), position: 99)
            XCTAssertNil(store.load())
            XCTAssertFalse(store.shouldSave(at: now))
        }
        store.activate(b)
        XCTAssertTrue(store.shouldSave(at: now))
        XCTAssertNil(store.load())
        store.save(song("local"), position: 17, at: now)
        store.activate(a)
        XCTAssertEqual(store.load()?.position, 42.5)
        let restart = PlaybackSessionStore(defaults: defaults)
        restart.activate(b)
        XCTAssertEqual(restart.load()?.position, 17)
        XCTAssertNil(defaults.object(forKey: "lastSong"))
    }

    @MainActor
    func testLegacyQueueWithoutDateAndInvalidIndex() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSessionStore(defaults: defaults)
        let owner = AccountScope(loggedIn: true, handle: "@first")
        store.activate(owner)
        let key = try XCTUnwrap(owner.key("lastSong"))
        let items = try JSONSerialization.jsonObject(with: JSONEncoder().encode([song("first"), song("second")]))
        for index in [1, 2] {
            let data = try JSONSerialization.data(withJSONObject: ["items": items, "index": index, "position": 32])
            defaults.set(data, forKey: key)
            if index == 2 {
                XCTAssertNil(store.load())
                continue
            }
            let point = try XCTUnwrap(store.load())
            XCTAssertEqual(point.song.videoId, "second")
            XCTAssertNil(point.savedAt)
            guard case .local? = store.select(saved: point, history: history("Today")) else {
                return XCTFail("An undated local play must keep its position")
            }
        }
    }

    @MainActor
    func testMigrationRequiresBothOwnersAndNeverReplacesANewerPosition() throws {
        for scenario in ["match", "changed", "existing"] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let a = AccountScope(loggedIn: true, handle: "@first")
            let b = AccountScope(loggedIn: true, handle: "@second")
            let key = try XCTUnwrap(a.key("lastSong"))
            let seed = PlaybackSessionStore(defaults: defaults)
            seed.activate(a)
            seed.save(song("old"), position: 73)
            let legacy = try XCTUnwrap(defaults.data(forKey: key))
            defaults.set(legacy, forKey: "lastSong")
            defaults.removeObject(forKey: key)
            if scenario == "existing" { seed.save(song("new"), position: 8) }
            MusicChannels(owner: MusicChannels.owner(of: "@first")).save(to: defaults)
            AccountScope.pinLegacyOwner(in: defaults)
            if scenario == "changed" {
                MusicChannels(owner: MusicChannels.owner(of: "@second")).save(to: defaults)
            }
            let store = PlaybackSessionStore(defaults: defaults)
            store.activate(b)
            XCTAssertNil(store.load())
            MusicChannels.forget(in: defaults)
            let restart = PlaybackSessionStore(defaults: defaults)
            restart.activate(a)
            switch scenario {
            case "match":
                XCTAssertEqual(restart.load()?.position, 73)
                XCTAssertEqual(defaults.data(forKey: key), legacy)
                XCTAssertNil(defaults.data(forKey: "lastSong"))
            case "changed":
                XCTAssertNil(restart.load())
                XCTAssertEqual(defaults.data(forKey: "lastSong"), legacy)
            default:
                XCTAssertEqual(restart.load()?.song.videoId, "new")
                XCTAssertEqual(restart.load()?.position, 8)
            }
        }
    }

    @MainActor
    func testHistoryPriorityAtDayBoundary() {
        let store = PlaybackSessionStore()
        let midnight = Calendar.current.startOfDay(for: Date())
        let old = PlaybackSessionStore.ResumePoint(song: song("local"), position: 42, savedAt: midnight.addingTimeInterval(-1))
        let current = PlaybackSessionStore.ResumePoint(song: song("local"), position: 42, savedAt: midnight)
        for title in ["Bugün", "Today"] {
            guard case .history? = store.select(saved: old, history: history(title), now: midnight),
                  case .local? = store.select(saved: current, history: history(title), now: midnight),
                  case .local? = store.select(saved: old, history: history(title, id: "local"), now: midnight) else {
                return XCTFail("Unexpected selection at midnight")
            }
        }
        guard case .local? = store.select(saved: old, history: history("Yesterday"), now: midnight),
              case .history? = store.select(saved: nil, history: history("Yesterday"), now: midnight) else {
            return XCTFail("Older history is only a fallback")
        }
    }
}
