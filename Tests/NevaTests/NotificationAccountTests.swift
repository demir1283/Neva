import Foundation
import XCTest
@testable import Neva

@MainActor
final class NotificationAccountTests: XCTestCase {
    private let a = AccountScope(loggedIn: true, handle: "@first")
    private let b = AccountScope(loggedIn: true, handle: "@second")
    private let item = MediaItem(uid: "release", kind: .album, title: "Test", subtitle: "",
                                 thumbnail: nil, videoId: "song", browseId: nil, params: nil, playlistId: nil,
                                 artists: [ArtistRef(name: "Artist", id: "UC_test")], album: nil, duration: nil,
                                 explicit: false, play: nil, wide: false, color: nil)

    func testLegacyNotificationDataAndMarksOnlyReachOwner() async throws {
        let suite = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        MusicChannels(owner: MusicChannels.owner(of: "@first")).save(to: d)
        AccountScope.pinLegacyOwner(in: d)
        d.set(["release"], forKey: "inboxSeen")
        d.set(["release": 12.0], forKey: "inboxFirstListed")
        d.set(["release": 15.0], forKey: "inboxReleaseDates")
        d.set(["UC_test|label"], forKey: "fakeReleaseSources")
        var requests = 0
        let check = ReleaseCheck(defaults: d) { _ in
            requests += 1
            return ["song": "Label"]
        }
        b.migratePreferences(in: d)
        let second = InboxPreferences(b, defaults: d)
        XCTAssertTrue(second.seen.isEmpty)
        XCTAssertTrue(second.dates("inboxFirstListed").isEmpty)
        a.migratePreferences(in: d)
        let first = InboxPreferences(a, defaults: d)
        XCTAssertTrue(first.seen.contains("release"))
        XCTAssertEqual(first.dates("inboxFirstListed")["release"], 12)
        XCTAssertEqual(first.dates("inboxReleaseDates")["release"], 15)
        check.activate(a)
        let filtered = await check.keepOwn([item])
        XCTAssertTrue(filtered.isEmpty)
        XCTAssertTrue(check.isFake(item))
        check.activate(b)
        let visible = await check.keepOwn([item])
        XCTAssertEqual(visible.count, 1)
        XCTAssertFalse(check.isFake(item))
        XCTAssertEqual(requests, 1)
        check.activate(a)
        await check.unmark(item)
        XCTAssertEqual(requests, 2)
        a.migratePreferences(in: d)
        let restarted = ReleaseCheck(defaults: d) { _ in ["song": "Label"] }
        restarted.activate(a)
        let afterUndo = await restarted.keepOwn([item])
        XCTAssertEqual(afterUndo.count, 1)
        for key in ["inboxSeen", "inboxReleaseDates", "inboxFirstListed", "fakeReleaseSources"] {
            XCTAssertNil(d.object(forKey: key))
        }
    }

    func testReadAndDateLimitsStayPerChannel() throws {
        let suite = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let first = InboxPreferences(a, defaults: d)
        first.markSeen((0..<410).map(String.init))
        first.markSeen(["new", "new", "1"])
        first.saveDates(Dictionary(uniqueKeysWithValues: (0..<320).map { (String($0), Double($0)) }),
                        for: "inboxFirstListed")
        let loaded = InboxPreferences(a, defaults: d)
        XCTAssertEqual(loaded.seen.count, 400)
        XCTAssertTrue(loaded.seen.contains("new"))
        XCTAssertFalse(loaded.seen.contains("399"))
        XCTAssertEqual(loaded.dates("inboxFirstListed").count, 300)
        XCTAssertNil(loaded.dates("inboxFirstListed")["0"])
        let second = InboxPreferences(b, defaults: d)
        second.markSeen(["other"])
        XCTAssertEqual(InboxPreferences(b, defaults: d).seen, ["other"])
        XCTAssertFalse(InboxPreferences(a, defaults: d).seen.contains("other"))
        let guest = InboxPreferences(.guest, defaults: d)
        guest.markSeen(["private"])
        XCTAssertTrue(InboxPreferences(.guest, defaults: d).seen.isEmpty)
    }

    func testLateDistributorCannotMarkAnotherChannel() async throws {
        let suite = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        var switchAccount: (() -> Void)?
        var requests = 0
        let check = ReleaseCheck(defaults: d) { _ in
            requests += 1
            switchAccount?()
            return ["song": "Label"]
        }
        check.activate(a)
        switchAccount = { [weak check, b] in check?.activate(b) }
        let stale = await check.markFake(item)
        XCTAssertFalse(stale)
        XCTAssertFalse(check.isFake(item))
        let key = try XCTUnwrap(b.key("fakeReleaseSources"))
        XCTAssertNil(d.object(forKey: key))
        switchAccount = nil
        let marked = await check.markFake(item)
        XCTAssertTrue(marked)
        XCTAssertEqual(requests, 2)
        check.activate(a)
        XCTAssertFalse(check.isFake(item))
        let visible = await check.keepOwn([item])
        XCTAssertEqual(visible.count, 1)
    }
}
