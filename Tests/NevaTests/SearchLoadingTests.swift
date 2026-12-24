import XCTest
@testable import Neva

@MainActor
final class SearchLoadingTests: XCTestCase {
    private func chip(_ title: String, _ params: String?) -> FilterChip {
        FilterChip(title: title, params: params, browseId: nil, selected: false)
    }

    func testFiltersSkipDuplicatesAndUnsupportedRows() {
        let chips = [chip("Songs", "one"), chip("Şarkılar", "one"), chip("Artists", nil),
                     chip("Podcasts", "pod"), chip("Albums", ""), chip("Topluluk", "two"),
                     chip("Çalma listeleri", "three")]
        XCTAssertEqual(SearchView.uniqueFilters(chips).map { $0.2 }, ["one", "two", "three"])
    }

    func testYouTubeRowLeavesOutWhatMusicResultsHave() {
        func video(_ id: String?) -> MediaItem {
            MediaItem(uid: "u-\(id ?? "none")", kind: .video, title: "", subtitle: "", thumbnail: nil, videoId: id, browseId: nil,
                      params: nil, playlistId: nil, artists: [], album: nil, duration: nil, explicit: false, play: nil,
                      wide: true, color: nil)
        }
        func shelf(_ items: [MediaItem], top: MediaItem? = nil) -> Shelf {
            Shelf(id: "s", title: "", strapline: nil, layout: .cards, items: items, more: nil, continuation: nil, top: top)
        }
        let page = BrowsePage(header: nil, chips: [], sections: [shelf([video("a")], top: video("b"))], continuation: nil)
        let left = SearchView.onlyOnYouTube(["a", "b", "c", "d", "e", nil].map(video), page: page,
                                            shelves: [shelf([video("c")])], songs: [video("d")])
        XCTAssertEqual(left.map(\.videoId), ["e"])
    }

    func testFilteredShelvesReuseOnlyExactFreshResults() async throws {
        let cache = PageCache { 0 }
        let query = "example"
        let page = BrowsePage(header: nil, chips: [], sections: [], continuation: nil)
        let expanded = ["songs", "official", "community"].map { id in
            SearchView.ExpandedShelf(kind: .songs, title: id,
                section: Shelf(id: id, title: id, strapline: nil, layout: .list, items: [],
                               more: nil, continuation: "next-" + id, top: nil), params: id)
        }
        let snapshot = SearchView.Snapshot(query: query, results: page, expanded: expanded,
                                           artistSongs: [], artistName: "")
        let key = PageCache.search(query)
        cache.store(snapshot, for: key, lifetime: 300)
        let expiry = cache.expiry(key)
        var calls = 0
        func load(_ q: String, _ params: String?) async throws -> Shelf? {
            try await SearchView.filteredShelf(query: q, params: params, cache: cache) {
                calls += 1
                return page
            }
        }
        for id in ["songs", "official", "community"] {
            let result = try await load(query, id)
            XCTAssertEqual(result?.continuation, "next-" + id)
        }
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(cache.expiry(key), expiry)
        _ = try await load("EXAMPLE", "songs")
        _ = try await load(query, nil)
        _ = try await load(query, "podcasts")
        cache.markStale { $0 == key }
        _ = try await load(query, "songs")
        cache.clear()
        _ = try await load(query, "songs")
        XCTAssertEqual(calls, 5)
    }

    func testRapidTypingOnlyStartsLastSearch() async throws {
        var calls = [String]()
        var pending: Task<Void, Never>?
        for i in 1...12 {
            pending?.cancel()
            let key = SearchView.SearchKey(session: 1, query: "term\(i)", chip: nil, refresh: 0, retry: 0)
            pending = Task { @MainActor in
                do { try await key.waitForTyping(after: "term\(i - 1)") } catch { return }
                calls.append(key.query)
            }
            await Task.yield()
        }
        await pending?.value
        XCTAssertEqual(calls, ["term12"])
    }
}
