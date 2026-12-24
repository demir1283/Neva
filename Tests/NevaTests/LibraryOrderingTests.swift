import Foundation
import XCTest
import Observation
@testable import Neva

@MainActor
final class LibraryOrderingTests: XCTestCase {
    private func album(_ id: Int, _ title: String) -> MediaItem {
        let key = "MPRE" + String(id)
        return MediaItem(uid: key, kind: .album, title: title, subtitle: "", thumbnail: nil,
                         videoId: nil, browseId: key, params: nil, playlistId: nil, artists: [],
                         album: nil, duration: nil, explicit: false, play: nil, wide: false, color: nil)
    }

    func testStablePageOrderAndInsertion() async {
        let names = ["İ", "Şarkı 10", "a", "Şarkı 2", "Ö", "a", "A"]
        for sort in LibrarySort.allCases {
            var raw: [MediaItem] = [], shown: [MediaItem] = []
            for n in 0..<20 {
                let page = (0..<13).map { album(n * 13 + $0, names[(n + $0) % names.count]) }
                raw += page
                shown = sort.merging(page, into: shown)
                XCTAssertEqual(shown, sort.apply(raw))
            }
            let added = album(300, "a")
            let index = sort.insertionIndex(for: added, in: shown)
            shown.insert(added, at: index)
            XCTAssertEqual(shown, sort.apply([added] + raw))
            let unchanged = await sort.changes(from: shown, page: shown, append: false)
            XCTAssertNil(unchanged)
            var changed = shown
            changed[0].subtitle = "Yeni"
            let update = await sort.changes(from: shown, page: changed, append: false)
            XCTAssertEqual(update, changed)
        }
    }

    private final class Source: LibrarySource {
        var loggedIn = true
        var calls: [String] = []
        var first: [MediaItem] = []
        var next: [MediaItem] = []
        var beforeMore: (() -> Void)?
        /// How many answers come back empty before the real ones.
        var emptyFirst = 0, emptyMore = 0
        /// First pages that come with only this many items, and no word of the rest.
        var short: [Int] = []
        func refreshLikedIndex() async {}
        func releaseScriptMemory() {}
        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            calls.append(name)
            if name == "libraryPage", emptyFirst > 0 {
                emptyFirst -= 1
                return LibraryPage(items: [], continuation: nil, ordered: false) as! T
            }
            if name == "more", emptyMore > 0 {
                emptyMore -= 1
                return MoreResult(items: [], continuation: nil) as! T
            }
            if name == "libraryPage", !short.isEmpty {
                return LibraryPage(items: Array(first.prefix(short.removeFirst())), continuation: nil, ordered: false) as! T
            }
            if name == "libraryPage" {
                return LibraryPage(items: first, continuation: next.isEmpty ? nil : "next", ordered: false) as! T
            }
            if name == "saveToLibrary" {
                return try JSONDecoder().decode(type, from: Data("{}".utf8))
            }
            beforeMore?()
            return MoreResult(items: next, continuation: nil) as! T
        }
    }

    func testCategoryObservationAndIdenticalReload() async {
        let store = LibraryStore(), source = Source()
        store.source = source
        source.first = [album(0, "A")]
        let changed = expectation(description: "Albums update")
        withObservationTracking {
            _ = store.items(in: .albums)
        } onChange: { changed.fulfill() }
        withObservationTracking {
            for list in LibraryFilter.allCases where list != .albums {
                _ = store.items(in: list)
                _ = store.isPaging(list)
                _ = store.order(for: list)
            }
        } onChange: { XCTFail("Unrelated category updated") }
        await store.load(.albums)
        await fulfillment(of: [changed], timeout: 1)
        withObservationTracking {
            _ = store.items(in: .albums)
        } onChange: { XCTFail("Identical reload published") }
        await store.load(.albums)
        XCTAssertEqual(store.items(in: .albums), source.first)
    }

    func testEmptyPagesAreAskedForOnceMore() async {
        let key = "librarySort.albums"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set("recent", forKey: key)
        for (first, more, calls) in [(1, 0, ["libraryPage", "libraryPage", "more"]),
                                     (0, 1, ["libraryPage", "more", "more"])] {
            let store = LibraryStore(retryAfter: .milliseconds(10)), source = Source()
            store.source = source
            source.first = [album(0, "C")]
            source.next = [album(1, "A")]
            source.emptyFirst = first
            source.emptyMore = more
            await store.load(.albums)
            await store.pagesDone(.albums)
            XCTAssertEqual(store.items(in: .albums), source.first + source.next)
            XCTAssertEqual(source.calls, calls)
        }
    }

    func testStayingEmptyIsTakenAsTheAnswer() async {
        let store = LibraryStore(retryAfter: .milliseconds(10)), source = Source()
        store.source = source
        source.first = [album(0, "C")]
        source.next = [album(1, "A")]
        source.emptyMore = 2
        await store.load(.albums)
        await store.pagesDone(.albums)
        XCTAssertEqual(store.items(in: .albums), source.first)
        XCTAssertEqual(source.calls, ["libraryPage", "more", "more"])
        XCTAssertFalse(store.isPaging(.albums))
        source.calls = []
        source.emptyFirst = 1
        await store.load(.podcasts)
        await store.pagesDone(.podcasts)
        XCTAssertEqual(source.calls, ["libraryPage"])
    }

    func testAShortListIsReadOnceMore() async throws {
        let key = "librarySort.albums"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set("recent", forKey: key)
        let store = LibraryStore(retryAfter: .milliseconds(10), confirmAfter: .milliseconds(100)), source = Source()
        store.source = source
        source.first = (0..<6).map { album($0, "A\($0)") }
        // The first reading of the session comes short.
        source.short = [2]
        await store.load(.albums)
        XCTAssertEqual(store.items(in: .albums).count, 2)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.items(in: .albums), source.first)
        XCTAssertEqual(source.calls.count, 2)
        // A refresh that comes short loses nothing on screen.
        source.short = [2]
        await store.load(.albums)
        XCTAssertEqual(store.items(in: .albums), source.first)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.items(in: .albums), source.first)
        // Really gone: missing twice.
        source.first = Array(source.first.prefix(3))
        await store.load(.albums)
        XCTAssertEqual(store.items(in: .albums).count, 6)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.items(in: .albums), source.first)
    }

    func testTwoReadingsAreJoinedInOrder() {
        let all = (0..<6).map { album($0, "A") }
        let some = [all[0], all[2], all[3], all[5]]
        XCTAssertEqual(LibraryStore.joined(some, [all[0], all[1], all[2]]), [all[0], all[1], all[2], all[3], all[5]])
        XCTAssertEqual(LibraryStore.joined([], all), all)
        XCTAssertEqual(LibraryStore.joined([all[1]], [all[0], all[1]]), [all[0], all[1]])
    }

    func testPagingRapidReorderAndAccountChange() async {
        let key = "librarySort.albums"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set("recent", forKey: key)
        let store = LibraryStore(), source = Source()
        store.source = source
        source.first = [album(0, "C"), album(1, "A")]
        source.next = [album(1, "A"), album(2, "B")]
        let raw = source.first + [source.next[1]]
        await store.load(.albums)
        await store.pagesDone()
        XCTAssertEqual(store.library.albums, raw)
        store.sort(.albums, .az)
        store.sort(.albums, .za)
        await store.pagesDone()
        XCTAssertEqual(store.library.albums, LibrarySort.za.apply(raw))
        XCTAssertEqual(source.calls, ["libraryPage", "more"])
        store.sort(.albums, .recent)
        await store.pagesDone()
        XCTAssertEqual(store.library.albums, raw)
        XCTAssertEqual(source.calls.count, 4)
        await store.load(.albums, pagingAfter: 0.02)
        let removed = await store.set(raw[0], false)
        XCTAssertTrue(removed)
        await store.pagesDone()
        XCTAssertEqual(store.library.albums, Array(raw.dropFirst()))
        source.beforeMore = { store.clear() }
        await store.load(.albums)
        await store.pagesDone()
        XCTAssertTrue(store.library.isEmpty)
        XCTAssertTrue(LibraryFilter.allCases.allSatisfy { !store.isPaging($0) })
    }
}
