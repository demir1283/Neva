import Foundation
import XCTest
@testable import Neva

@MainActor
func assembleHome(_ parts: HomeParts,
                  profile: ListeningProfile = ListeningProfile(plays: [], ratings: [], now: Date()),
                  hidden: Set<String> = []) async throws -> BrowsePage? {
    let context = try await HomeRecommendations(profile: profile, hidden: hidden)
    return HomeAssembly.assemble(parts, using: HomeAssembly.basis(parts, context: context))
}

@MainActor
final class HomeRecommendationsTests: XCTestCase {
    private func item(_ title: String, kind: MediaKind = .artist) -> MediaItem {
        MediaItem(uid: title, kind: kind, title: title, subtitle: "", thumbnail: nil,
                  videoId: kind == .song ? title : nil, browseId: "UC" + title, params: nil,
                  playlistId: kind == .playlist ? "RDCLAK" + title : nil,
                  artists: [], album: nil, duration: nil, explicit: false, play: nil, wide: false, color: nil)
    }

    private func page(_ items: [MediaItem]) -> BrowsePage {
        let row = Shelf(id: "items", title: "Albums", strapline: nil, layout: .cards,
                        items: items, more: nil, continuation: nil, top: nil)
        return BrowsePage(header: nil, chips: [], sections: [row], continuation: nil)
    }

    private func profile() -> ListeningProfile {
        let now = Date()
        let plays = (0..<64).map { i in
            ListeningProfile.Play(t: Int(now.timeIntervalSince1970) - i, v: "id\(i)", ti: i == 0 ? "Melodic Techno" : "Song \(i)",
                              ar: ["Artist \(i % 16)"], ai: ["UC\(i % 16)"], ty: nil,
                              len: 180, heard: 170, end: "stop")
        }
        return ListeningProfile(plays: plays, ratings: [], now: now)
    }

    func testGenrePhrasesAndPlaylistChangesStayLocalToBuild() async throws {
        let context = try await HomeRecommendations(profile: profile(), hidden: [])
        XCTAssertEqual(context.genres(for: []), ["melodic techno"])
        let lists = [item("DÉEP-HOUSE", kind: .playlist), item("Rockabilly", kind: .playlist)]
        XCTAssertEqual(context.genres(for: lists), ["deep house", "melodic techno"])
        XCTAssertEqual(context.genres(for: lists), ["deep house", "melodic techno"])
        XCTAssertEqual(context.genres(for: []), ["melodic techno"])
        let empty = ListeningProfile(plays: [], ratings: [], now: Date())
        let other = try await HomeRecommendations(profile: empty, hidden: [])
        XCTAssertTrue(other.genres(for: []).isEmpty)
        let mixed = ["Jazz jazz jazz", "Deep House", "Deep House 2", "Melodic Techno", "Melodic Techno 2", "Melodic Techno 3"]
        XCTAssertEqual(other.genres(for: mixed.map { item($0, kind: .playlist) }), ["melodic techno", "deep house", "jazz"])
    }

    func testPreparedGenresMatchAndCancelledScanDoesNotReplaceResult() async throws {
        let context = try await HomeRecommendations(profile: profile(), hidden: [])
        let lists = [item("Deep House", kind: .playlist)]
        let result = try await context.prepareGenres(for: lists)
        XCTAssertEqual(result, ["deep house", "melodic techno"])
        let scan = Task { try await context.prepareGenres(for: []) }
        scan.cancel()
        do {
            _ = try await scan.value
            XCTFail("Cancelled scan returned a result")
        } catch is CancellationError {}
        XCTAssertEqual(context.genres(for: lists), result)
    }

    func testPreparedRankingsKeepProfileOrderAndFiltering() async throws {
        let p = profile()
        let context = try await HomeRecommendations(profile: p, hidden: ["id1"])
        XCTAssertEqual(context.favourites.map(\.videoId), p.favourites(limit: 40).map(\.videoId))
        XCTAssertEqual(context.topArtists.map(\.name), p.topArtists(limit: 12).map(\.name))
        XCTAssertEqual(context.topArtists.map(\.seed.videoId), p.topArtists(limit: 12).map(\.seed.videoId))
        XCTAssertEqual(context.setArtists.map(\.name), p.topListened(limit: 60).map(\.name))
        XCTAssertEqual(context.setSeeds, p.setSeeds(limit: 3).map(\.videoId))
        let quick = p.allTime(limit: 30) + p.favourites(limit: 40).prefix(30)
        XCTAssertEqual(context.quickFavourites.compactMap(\.videoId), quick.map(\.videoId).filter { $0 != "id1" })
    }

    func testRecentAndAgainRowsComeFromYouTube() async throws {
        var parts = HomeParts(music: page([]), subs: [], ownerName: "", seed: 1)
        let p = profile()
        // The Mac's own history alone makes neither row.
        var made = try await assembleHome(parts, profile: p)
        XCTAssertFalse(made?.sections.contains { ["home-recent", "home-again"].contains($0.id) } ?? false)

        let songs = (0..<8).map { item("Played \($0)", kind: .song) }
        parts.history = page([songs[0], songs[1], songs[0]] + songs.dropFirst(2) + [item("An artist")])
        let again = Shelf(id: "yt", title: "Yeniden dinleyin", strapline: nil, layout: .cards,
                          items: (0..<5).map { item("Again \($0)", kind: .album) }, more: nil, continuation: nil, top: nil)
        parts.music = BrowsePage(header: nil, chips: [], sections: [again], continuation: nil)
        made = try await assembleHome(parts, profile: p, hidden: ["Played 7"])
        XCTAssertEqual(made?.sections.first { $0.id == "home-recent" }?.items.map(\.title), songs.dropLast().map(\.title))
        XCTAssertEqual(made?.sections.first { $0.id == "home-again" }?.items, again.items)
        XCTAssertFalse(made?.sections.contains { $0.id == "yt" } ?? true)
    }

    func testTasteComesFromYouTubesHistoryAndLikes() {
        func song(_ title: String, by artist: String, _ duration: String = "3:20") -> MediaItem {
            var s = item(title, kind: .song)
            s.artists = [ArtistRef(name: artist, id: "UC" + artist)]
            s.duration = duration
            return s
        }
        func section(_ items: [MediaItem]) -> Shelf {
            Shelf(id: UUID().uuidString, title: "", strapline: nil, layout: .list, items: items, more: nil, continuation: nil, top: nil)
        }
        let set = song("Set", by: "Club", "2:14:29")
        let history = BrowsePage(header: nil, chips: [], sections: [
            section([song("A", by: "One"), set, item("An artist")]), section([song("A", by: "One"), song("B", by: "Two")]),
        ], continuation: nil)
        let p = ListeningProfile(history: history, liked: page([song("B", by: "Two"), song("L", by: "Three")]),
                                 disliked: ["A"], now: Date())
        XCTAssertEqual(p.tracks["A"]?.plays, 2)
        XCTAssertTrue(p.isUnwanted("A"))
        XCTAssertEqual(p.tracks["B"]?.plays, 1)                 // liked and played: one play
        XCTAssertGreaterThan(p.affinity("Two"), p.affinity("Three"))
        XCTAssertGreaterThan(p.affinity("Three"), 0)
        XCTAssertEqual(p.setSeeds(limit: 3).map(\.videoId), ["Set"])
        XCTAssertEqual(p.listened("Club"), 600)
        XCTAssertEqual(p.recentArtists(limit: 1).first?.name, "Club")
        XCTAssertEqual(ListeningProfile.seconds("2:14:29"), 8069)
        XCTAssertEqual(ListeningProfile.seconds("Video"), 0)
        // An artist disliked as a whole: none of their songs count.
        let without = ListeningProfile(history: history, liked: nil, disliked: ["UCTwo"], now: Date())
        XCTAssertNil(without.tracks["B"])
        XCTAssertNotNil(without.tracks["A"])
        var featured = song("F", by: "Two")
        featured.artists.append(ArtistRef(name: "One", id: "UCOne"))
        XCTAssertTrue(Set(["UCOne"]).hides(featured))
        XCTAssertFalse(Set(["UCThree"]).hides(featured))
        XCTAssertTrue(ListeningProfile(history: nil, liked: nil, disliked: [], now: Date()).tracks.isEmpty)
    }

    func testCancelledPreparationDoesNotReturnContext() async throws {
        let p = profile()
        let task = Task { try await HomeRecommendations(profile: p, hidden: []) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled preparation returned a context")
        } catch is CancellationError {}
    }

    func testSnapshotFiltersAndRestoresWithoutChangingRowIdentity() throws {
        let a = item("a", kind: .song), b = item("b", kind: .song)
        let snapshot = HomeSnapshot(page([a, b, a, b]))
        let original = try XCTUnwrap(snapshot.visibleRows(hidden: []).first)
        for _ in 0..<2 {
            let filtered = try XCTUnwrap(snapshot.visibleRows(hidden: ["a"]).first)
            XCTAssertEqual(filtered.shelf.items, [b, b])
            XCTAssertEqual(filtered.id, original.id)
            XCTAssertEqual(filtered.key, original.key)
        }
        XCTAssertTrue(snapshot.visibleRows(hidden: ["a", "b"]).isEmpty)
        XCTAssertEqual(snapshot.visibleRows(hidden: ["b"]).first?.shelf.items, [a, a])
        XCTAssertEqual(snapshot.visibleRows(hidden: []).first?.shelf.items, original.shelf.items)
        XCTAssertFalse(snapshot.isEmpty)
    }

    func testSnapshotMatchesPageComparisonAcrossUpdates() {
        let original = page([item("a"), item("b")])
        let snapshot = HomeSnapshot(original)
        var variants = [original]
        for i in 0..<6 {
            var next = original
            switch i {
            case 0: next.sections[0].items.reverse()
            case 1: next.sections[0].items[0].thumbnail = "new"
            case 2: next.sections[0].items[0].unread = true
            case 3: next.sections[0].items[0].artists = [ArtistRef(name: "New", id: "artist")]
            case 4:
                let chip = FilterChip(title: "Jazz", params: nil, browseId: nil, selected: true)
                next = BrowsePage(header: nil, chips: [chip], sections: original.sections, continuation: nil)
            default: next.continuation = "next"
            }
            variants.append(next)
        }
        for candidate in variants {
            XCTAssertEqual(snapshot.sameContent(as: HomeSnapshot(candidate)), original.sameContent(as: candidate))
        }
    }

    func testNavigationRowsStillDelegateFilteringToShelfView() {
        let nav = Shelf(id: "nav", title: "", strapline: nil, layout: .nav,
                        items: [item("a", kind: .song)], more: nil, continuation: nil, top: nil)
        var input = page([item("a", kind: .song)])
        input.sections.append(nav)
        let visible = HomeSnapshot(input).visibleRows(hidden: ["a"])
        XCTAssertEqual(visible.map(\.id), ["nav"])
        XCTAssertEqual(visible.first?.shelf.items, nav.items)
    }

    @MainActor
    private final class Source: HomePageSource {
        var pages: [String: BrowsePage] = [:]
        var requests: [BrowseTarget] = []

        func page(for target: BrowseTarget, force: Bool) async throws -> BrowsePage {
            XCTAssertFalse(force)
            requests.append(target)
            guard let page = pages[target.browseId] else { throw URLError(.notConnectedToInternet) }
            return page
        }

        var results: [String: BrowsePage] = [:]
        func search(_ query: String, params: String?) async throws -> BrowsePage {
            guard let page = results[query] else { throw URLError(.notConnectedToInternet) }
            return page
        }
    }

    func testPagesKeepPositionsWhenRequestsFailOrIDsAreEmpty() async {
        let source = Source()
        source.pages["VL1"] = page([item("List")])
        source.pages["UC2"] = page([item("Artist")])
        let results = await HomeSources.pages(source, [("VL1", "filter"), ("", nil), ("MPRE1", nil), ("UC2", nil)])
        XCTAssertEqual(results.map { $0.sections.first?.items.first?.title }, ["List", nil, nil, "Artist"])
        XCTAssertEqual(source.requests.count, 3)
        XCTAssertEqual(source.requests.first { $0.browseId == "VL1" }?.params, "filter")
        XCTAssertEqual(source.requests.first { $0.browseId == "MPRE1" }?.kind, .album)
    }

    private func artistPage(_ picture: String?, portrait: Bool? = nil) -> BrowsePage {
        var header = PageHeader(style: .artist, title: "", subtitle: "", secondSubtitle: "", strapline: "", description: "",
                                thumbnail: picture, strapThumb: nil, subscribers: "", play: nil, shuffle: nil, radio: nil, artists: [])
        header.portrait = portrait
        return BrowsePage(header: header, chips: [], sections: [], continuation: nil)
    }

    func testAPickShowsAWidePictureOrNone() async {
        let source = Source()
        let pick = item("Jazz", kind: .playlist)
        var song = item("Song", kind: .song)
        song.artists = [ArtistRef(name: "First", id: "UC1"), ArtistRef(name: "Second", id: "UC2")]
        // The list's page doesn't answer: worth asking again.
        var photo = await HomePicks.photo(of: pick, source)
        XCTAssertEqual(photo, .failed)
        source.pages["UCJazz"] = page([song])
        // A profile picture isn't taken for a wide one: the next artist's is.
        source.pages["UC1"] = artistPage("https://x/a=w1200-h1200-p", portrait: true)
        source.pages["UC2"] = artistPage("https://x/b=w1200-h1200-p")
        photo = await HomePicks.photo(of: pick, source)
        XCTAssertEqual(photo, .found("https://x/b=w1280-h720-p"))
        source.pages["UC2"] = artistPage(nil)
        photo = await HomePicks.photo(of: pick, source)
        XCTAssertEqual(photo, HomePicks.Photo.none)
        source.pages["UC2"] = nil
        photo = await HomePicks.photo(of: pick, source)
        XCTAssertEqual(photo, .failed)
    }

    func testAVideosArtistIsFoundByTheChannelsName() async {
        let source = Source()
        var video = item("Live set", kind: .video)
        video.artists = [ArtistRef(name: "Someone", id: "UCChannel")]
        source.pages["UCChannel"] = artistPage("https://x/me=w1200-h1200-p", portrait: true)
        var photo = await HomePicks.photo(of: video, source)
        XCTAssertEqual(photo, .failed)      // the search didn't answer
        source.results["Someone"] = page([item("Someone Else"), item("Someone")])
        source.pages["UCSomeone"] = artistPage("https://x/wide=w1200-h1200-p")
        photo = await HomePicks.photo(of: video, source)
        XCTAssertEqual(photo, .found("https://x/wide=w1280-h720-p"))
        source.results["Someone"] = page([item("Someone Else")])
        photo = await HomePicks.photo(of: video, source)
        XCTAssertEqual(photo, HomePicks.Photo.none)
    }

    func testOtherPicksLeaveTheShownOneInPlace() {
        let old = (0..<5).map { item("Old \($0)") }, new = (0..<5).map { item("New \($0)") }
        XCTAssertEqual(HomePicks.turned(old, at: 1, to: new, without: []).map(\.title),
                       ["New 2", "Old 1", "Old 2", "New 0", "New 1"])
        // At the end, the next one is the first.
        XCTAssertEqual(HomePicks.turned(old, at: 4, to: new, without: []).map(\.title),
                       ["Old 0", "New 0", "New 1", "New 2", "Old 4"])
        // A hidden one goes; each is there once.
        XCTAssertEqual(HomePicks.turned(old, at: 1, to: [old[2], old[3]], without: ["UCOld 1"]).map(\.title), ["Old 3", "Old 2"])
        XCTAssertEqual(HomePicks.turned([], at: 0, to: new, without: []), new)
    }

    func testPicksGoIntoTheirKeptPlace() {
        let stations = (0..<4).map { item("Station \($0)", kind: .artistRadio) }
        func home(pending: Bool?) -> BrowsePage {
            BrowsePage(header: nil, chips: [], sections: [
                Shelf(id: "home-picks", title: "", strapline: nil, layout: .picks, items: stations,
                      more: nil, continuation: nil, top: nil, pending: pending),
            ], continuation: nil)
        }
        let picks = (0..<3).map { item("Pick \($0)", kind: .album) }
        let waiting = home(pending: true)
        let placed = HomePicks.placed(picks, in: waiting)
        XCTAssertEqual(placed?.sections.first?.items, picks + stations)
        XCTAssertNil(placed?.sections.first?.pending)
        // None found: the place goes too, and the page counts as another one.
        let none = HomePicks.placed([], in: waiting)
        XCTAssertEqual(none?.sections.first?.items, stations)
        XCTAssertNotEqual(none?.sections.first?.contentKey, waiting.sections.first?.contentKey)
        XCTAssertNil(HomePicks.placed(picks, in: home(pending: nil)))
    }

    func testAReleasesOwnVideoIsNotPickedBesideIt() {
        var release = item("Sunrise", kind: .album), clip = item("Artist - Sunrise", kind: .video), other = item("Sunrise", kind: .video)
        release.artists = [ArtistRef(name: "Artist", id: "UCa")]
        clip.artists = release.artists
        other.artists = [ArtistRef(name: "Someone", id: "UCb")]
        XCTAssertEqual(HomePicks.clips([clip, other], besides: [release]), [other])
    }

    func testTheShowcaseIsFilledToItsNumber() {
        let all = (0..<30).map { item("P\($0)") }
        HomePicks.keep(Array(all.prefix(20)), session: 7)
        let few = HomePicks.filled(Array(all[20..<25]), with: [all[25], all[20]], session: 7) { $0.title != "P0" }
        XCTAssertEqual(few.count, 20)
        XCTAssertEqual(few.prefix(6).map(\.title), ["P20", "P21", "P22", "P23", "P24", "P25"])
        XCTAssertFalse(few.contains { $0.title == "P0" })
        // Another account's set isn't used.
        XCTAssertEqual(HomePicks.filled([all[1]], session: 8) { _ in true }.count, 1)
    }

    func testNotificationRowKeepsUnavailableAlbumAndLimitsSongs() async {
        let source = Source()
        var album = item("New", kind: .album)
        album.unread = true
        source.pages["UCNew"] = page((1...4).map { item("Song \($0)", kind: .song) })
        let missing = item("Missing", kind: .album)
        let row = await HomeNotifications.notificationRow(source, [album, missing])
        XCTAssertEqual(row.map(\.title), ["Song 1", "Missing", "Song 2", "Song 3"])
        XCTAssertEqual(row.first?.album?.id, album.browseId)
        XCTAssertEqual(row.first?.unread, true)
    }

    func testCategoryKeepsOfficialPlaylistsAndSongs() {
        let songs = [item("A", kind: .song), item("B", kind: .song)]
        let list = item("Official", kind: .playlist)
        let filtered = HomeContentRules.categoryPage(page(songs + [list, item("Artist")]))
        XCTAssertEqual(filtered.sections.first?.items, songs + [list])
    }

    func testPicksPrioritizeFollowedArtistsAndKeepLimits() async throws {
        let context = try await HomeRecommendations(profile: profile(), hidden: ["UCAlbum 0"])
        var albums = (0..<10).map { item("Album \($0)", kind: .album) }
        albums[9].artists = [ArtistRef(name: "Followed", id: "UCFollowed")]
        let videos = (0..<6).map { item("Video \($0)", kind: .video) }
        let lists = (0..<10).map { item("List \($0)", kind: .playlist) }
        let picks = HomePicks.candidates(music: page([lists[0]]), editorial: lists,
                                         releases: page(albums), notifications: videos,
                                         subs: [item("Followed")], context: context)
        XCTAssertEqual(picks.count, 20)
        // First cycle alternates: followed album, notification video, trending playlist.
        XCTAssertEqual(picks.prefix(3).map(\.title), ["Album 9", "Video 0", "List 0"])
        XCTAssertFalse(picks.contains { $0.title == "Album 0" })
        XCTAssertTrue(picks.contains { $0.kind == .video })
        XCTAssertTrue(picks.contains { $0.kind == .playlist })
        // Even with no notification videos, remaining pools fill up to 20 cards.
        let extraAlbums = (0..<14).map { item("Extra Album \($0)", kind: .album) }
        let withoutVideos = HomePicks.candidates(music: page([lists[0]]), editorial: lists,
                                                 releases: page(extraAlbums), notifications: [],
                                                 subs: [item("Followed")], context: context)
        XCTAssertEqual(withoutVideos.count, 20)
    }

    func testStationsAreRandomSubscriptions() async throws {
        let context = try await HomeRecommendations(profile: profile(), hidden: [])
        let subs = (0..<25).map { item("Library \($0)", kind: .artist) }
        var rng = SeededRandom(seed: 7)
        // The charts and the listening history don't mix in.
        let stations = context.stationArtists(for: subs, world: page([item("Chart")]), using: &rng)
        XCTAssertEqual(stations.count, 15)
        XCTAssertTrue(stations.allSatisfy { $0.title.hasPrefix("Library ") })
        XCTAssertEqual(Set(stations.map(\.uid)).count, 15)
        // Another build, another draw.
        var rng2 = SeededRandom(seed: 99)
        XCTAssertNotEqual(stations.map(\.uid), context.stationArtists(for: subs, using: &rng2).map(\.uid))
    }

    func testStationsComeFromTheChartsWithoutSubscriptions() async throws {
        let context = try await HomeRecommendations(profile: profile(), hidden: [])
        var song = item("Song", kind: .song)
        song.artists = [ArtistRef(name: "Of a song", id: "UCsong")]
        let local = page((0..<10).map { item("Local \($0)") })
        let world = page((0..<10).map { item("World \($0)") } + [song])
        XCTAssertTrue(context.needsChartStations([]))
        var rng = SeededRandom(seed: 7)
        let stations = context.stationArtists(for: [], local: local, world: world, using: &rng)
        XCTAssertEqual(stations.count, 15)
        XCTAssertGreaterThanOrEqual(stations.filter { $0.title.hasPrefix("Local ") }.count, 7)
        XCTAssertGreaterThanOrEqual(stations.filter { !$0.title.hasPrefix("Local ") }.count, 7)
        // Nothing known yet (the first step of a cold start): no stations.
        XCTAssertTrue(context.stationArtists(for: [], using: &rng).isEmpty)
    }

    func testSharedBasisKeepsLateRowsAndMatchesFreshAssembly() async throws {
        let profile = profile()
        let context = try await HomeRecommendations(profile: profile, hidden: ["id1"])
        var parts = HomeParts(music: page([]), subs: [], ownerName: "", seed: 42)
        let first = HomeAssembly.basis(parts, context: context)
        XCTAssertTrue(first.followed.isEmpty)
        _ = HomeAssembly.assemble(parts, using: first)
        parts.subs = (0..<8).map { item("Followed \($0)") }
        parts.playlists = [item("Jazz", kind: .playlist)]
        let full = HomeAssembly.basis(parts, context: context)
        XCTAssertEqual(full.followed.count, 8)
        let second = try XCTUnwrap(HomeAssembly.assemble(parts, using: full))
        XCTAssertFalse(second.sections.contains { $0.id == "home-sets" })
        parts.noteItems = [item("New 1", kind: .song), item("New 2", kind: .song)]
        parts.sets.searched = (0..<8).map {
            YouTubeVideo(item: item("Jazz \($0)", kind: .song), channel: "", channelId: nil,
                         seconds: 3600, mix: false, ageDays: nil, avatar: nil)
        }
        let final = try XCTUnwrap(HomeAssembly.assemble(parts, using: full))
        let rebuilt = try await assembleHome(parts, profile: profile, hidden: ["id1"])
        let fresh = try XCTUnwrap(rebuilt)
        XCTAssertTrue(final.sections.contains { $0.id == "home-sets" })
        XCTAssertTrue(final.sections.contains { $0.id == "home-notifications" })
        XCTAssertEqual(final.sections.map(\.id), fresh.sections.map(\.id))
        XCTAssertEqual(final.sections.map { $0.items.map(\.uid) }, fresh.sections.map { $0.items.map(\.uid) })
        XCTAssertFalse(final.sections.flatMap(\.items).contains { $0.videoId == "id1" })
    }
}
