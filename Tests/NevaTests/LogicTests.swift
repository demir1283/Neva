import XCTest
@testable import Neva

/// Which version is newer (the update check).
final class VersionTests: XCTestCase {
    @MainActor
    func testNewerVersions() {
        XCTAssertTrue(Updater.isNewer("2.7.1", than: "2.7.0"))
        XCTAssertTrue(Updater.isNewer("2.10.0", than: "2.9.9"))
        XCTAssertTrue(Updater.isNewer("3.0", than: "2.99.99"))
    }

    @MainActor
    func testSameOrOlderVersions() {
        XCTAssertFalse(Updater.isNewer("2.7", than: "2.7.0"))
        XCTAssertFalse(Updater.isNewer("2.6.9", than: "2.7.0"))
        XCTAssertFalse(Updater.isNewer("2.7.0", than: "2.7.0"))
    }
}

/// Telling the same song apart from other versions (radio cleanup, playlist and liked
/// indicators).
final class SongMatchingTests: XCTestCase {
    func testDecorationsAreDropped() {
        XCTAssertEqual(QueueCurator.stripDecorations("Innerbloom (Official Video)"), "Innerbloom")
        XCTAssertEqual(QueueCurator.stripDecorations("Song [Lyric Video]"), "Song")
        XCTAssertEqual(QueueCurator.stripDecorations("Song feat. Someone"), "Song")
    }

    func testVersionsAreKept() {
        XCTAssertEqual(QueueCurator.stripDecorations("Song (Extended Mix)"), "Song (Extended Mix)")
        XCTAssertEqual(QueueCurator.stripDecorations("Song (Live)"), "Song (Live)")
    }

    func testNormalize() {
        XCTAssertEqual(QueueCurator.normalize("Charlotte de Witte"), "charlotte de witte")
        XCTAssertEqual(QueueCurator.normalize("RÜFÜS DU SOL"), "rufus du sol")
        XCTAssertEqual(QueueCurator.normalize("  A-ha!  "), "a ha")
    }

    func testSongAndVideoShareAKey() {
        let video = IndexedPlaylist.key(title: "Innerbloom (Official Video)", artist: "RÜFÜS DU SOL, Hans Zimmer")
        let song = IndexedPlaylist.key(title: "Innerbloom", artist: "RÜFÜS DU SOL")
        XCTAssertNotNil(video)
        XCTAssertEqual(video, song)
    }

    func testDifferentSongsDiffer() {
        XCTAssertNotEqual(IndexedPlaylist.key(title: "Innerbloom", artist: "RÜFÜS DU SOL"),
                          IndexedPlaylist.key(title: "Underwater", artist: "RÜFÜS DU SOL"))
        XCTAssertNil(IndexedPlaylist.key(title: "X", artist: "Someone"))
    }
}

/// Reading an audio file's index ("sidx" box) into the pieces the playlist lists.
final class AudioIndexTests: XCTestCase {
    /// A version-0 sidx box: timescale 1000, the given pieces of 10 s each.
    private func sidx(sizes: [Int], firstOffset: Int = 0) -> Data {
        func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        let boxSize = 32 + sizes.count * 12
        var b: [UInt8] = []
        b += u32(boxSize) + Array("sidx".utf8)
        b += [0, 0, 0, 0]                    // version 0, flags
        b += u32(1)                          // reference id
        b += u32(1000)                       // timescale
        b += u32(0)                          // earliest presentation time
        b += u32(firstOffset)
        b += [0, 0]                          // reserved
        b += [UInt8(sizes.count >> 8), UInt8(sizes.count & 0xFF)]
        for size in sizes {
            b += u32(size)                   // reference type 0 + size
            b += u32(10_000)                 // 10 s
            b += u32(0x9000_0000)            // starts with a SAP
        }
        return Data(b)
    }

    func testPiecesFollowTheIndex() throws {
        let pieces = try XCTUnwrap(DashToHLS.pieces(sidx: sidx(sizes: [100, 200, 300, 400]), at: 1000))
        XCTAssertEqual(pieces.map(\.offset), [1080, 1180, 1380, 1680])
        XCTAssertEqual(pieces.map(\.size), [100, 200, 300, 400])
        XCTAssertEqual(pieces.map(\.seconds), [10, 10, 10, 10])
    }

    func testFirstPieceAloneThenJoinedParts() throws {
        let pieces = try XCTUnwrap(DashToHLS.pieces(sidx: sidx(sizes: [100, 200, 300, 400]), at: 1000))
        let parts = DashToHLS.joined(pieces)
        XCTAssertEqual(parts.map(\.offset), [1080, 1180])
        XCTAssertEqual(parts.map(\.size), [100, 900])
        XCTAssertEqual(parts.map(\.seconds), [10, 30])
    }

    func testNotAnIndex() {
        var bad = sidx(sizes: [100])
        bad[4] = 0x6D   // "midx"
        XCTAssertNil(DashToHLS.pieces(sidx: bad, at: 0))
        XCTAssertNil(DashToHLS.pieces(sidx: Data([0, 1, 2]), at: 0))
    }
}

/// Volume leveling: every song is brought to 6 dB below YouTube's reference; songs
/// already below it stay, and a song without a measurement counts as the reference.
final class LevelingTests: XCTestCase {
    @MainActor
    func testSongsAboveTheTargetAreTurnedDownToIt() {
        XCTAssertEqual(YTMusic.gain(for: 6), 0.251, accuracy: 0.001)    // −12 dB
        XCTAssertEqual(YTMusic.gain(for: 0), 0.501, accuracy: 0.001)    // −6 dB
        XCTAssertEqual(YTMusic.gain(for: -3), 0.708, accuracy: 0.001)   // −3 dB
    }

    @MainActor
    func testSongsAtOrBelowTheTargetStay() {
        XCTAssertEqual(YTMusic.gain(for: -6), 1)
        XCTAssertEqual(YTMusic.gain(for: -9), 1)
    }

    @MainActor
    func testUnmeasuredSongsCountAsTheReference() {
        XCTAssertEqual(YTMusic.gain(for: nil), 0.501, accuracy: 0.001)
    }
}

/// "Your listening": what counts, for which period, and who comes first.
final class ListeningSummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func play(_ v: String, _ title: String, _ artists: [(String, String)], heard: Int, daysAgo: Double) -> ListeningLog.Play {
        ListeningLog.Play(t: Int(now.timeIntervalSince1970 - daysAgo * 86_400), v: v, ti: title,
                          ar: artists.map(\.0), ai: artists.map(\.1), ty: "MUSIC_VIDEO_TYPE_ATV",
                          len: 200, heard: heard, at: heard, end: "done", src: "list")
    }

    private var plays: [ListeningLog.Play] {
        [
            play("a", "Song A", [("Artist 1", "UC1")], heard: 200, daysAgo: 1),
            play("a", "Song A", [("Artist 1", "UC1")], heard: 200, daysAgo: 2),
            play("b", "Song B", [("Artist 1", "UC1"), ("Artist 2", "UC2")], heard: 100, daysAgo: 3),
            play("c", "Skipped", [("Artist 3", "UC3")], heard: 10, daysAgo: 1),     // under 30 s
            play("d", "Old", [("Artist 4", "UC4")], heard: 150, daysAgo: 40),       // before the last 30 days
        ]
    }

    func testLastThirtyDays() {
        let s = ListeningSummary(plays: plays, period: .month, now: now, calendar: utc)
        XCTAssertEqual(s.plays, 3)
        XCTAssertEqual(s.seconds, 500)
        XCTAssertEqual(s.songCount, 2)
        XCTAssertEqual(s.artistCount, 2)
        XCTAssertEqual(s.topArtists.first?.name, "Artist 1")
        XCTAssertEqual(s.topArtists.first?.seconds, 500)
        XCTAssertEqual(s.topArtists.last?.name, "Artist 2")      // a joint song counts for both
        XCTAssertEqual(s.topSongs.first?.id, "a")
        XCTAssertEqual(s.topSongs.first?.plays, 2)
    }

    func testAllTimeKeepsOlderPlays() {
        let s = ListeningSummary(plays: plays, period: .all, now: now, calendar: utc)
        XCTAssertEqual(s.plays, 4)
        XCTAssertEqual(s.seconds, 650)
    }

    func testNothingHeard() {
        XCTAssertTrue(ListeningSummary(plays: [], period: .week, now: now, calendar: utc).isEmpty)
    }
}

/// Crossfade: where songs may overlap, and the curve they overlap with.
final class CrossfadeTests: XCTestCase {
    private func entry(_ id: String, _ duration: String, album: String? = nil) -> QueueEntry {
        QueueEntry(index: 0, title: id, subtitle: "", duration: duration, thumbnail: nil, selected: false,
                   videoId: id, album: album.map { AlbumRef(name: $0, id: $0) })
    }

    @MainActor
    func testOrdinarySongsMayOverlap() {
        XCTAssertTrue(YTMusic.mayCrossfade(from: entry("a", "3:45"), to: entry("b", "4:10"),
                                           repeatOne: false, sleepAtEnd: false))
        XCTAssertTrue(YTMusic.mayCrossfade(from: entry("a", "3:45", album: "X"), to: entry("b", "4:10", album: "Y"),
                                           repeatOne: false, sleepAtEnd: false))
    }

    @MainActor
    func testNoOverlapWhereTheSongsShouldStayApart() {
        let a = entry("a", "3:45"), b = entry("b", "4:10")
        XCTAssertFalse(YTMusic.mayCrossfade(from: a, to: b, repeatOne: true, sleepAtEnd: false))
        XCTAssertFalse(YTMusic.mayCrossfade(from: a, to: b, repeatOne: false, sleepAtEnd: true))
        // Into or out of a long set.
        XCTAssertFalse(YTMusic.mayCrossfade(from: entry("a", "1:02:00"), to: b, repeatOne: false, sleepAtEnd: false))
        XCTAssertFalse(YTMusic.mayCrossfade(from: a, to: entry("b", "45:00"), repeatOne: false, sleepAtEnd: false))
        // Very short songs.
        XCTAssertFalse(YTMusic.mayCrossfade(from: entry("a", "0:20"), to: b, repeatOne: false, sleepAtEnd: false))
        // Consecutive songs of one album.
        XCTAssertFalse(YTMusic.mayCrossfade(from: entry("a", "3:45", album: "X"), to: entry("b", "4:10", album: "X"),
                                            repeatOne: false, sleepAtEnd: false))
    }

    @MainActor
    func testTheButtonStepsThroughTheLengthsThenTurnsOff() {
        XCTAssertEqual(CrossfadeButton.step(after: 0), 3)
        XCTAssertEqual(CrossfadeButton.step(after: 3), 6)
        XCTAssertEqual(CrossfadeButton.step(after: 9), 12)
        XCTAssertEqual(CrossfadeButton.step(after: 12), 0)
        XCTAssertEqual(CrossfadeButton.step(after: 5), 3)   // an unknown value starts over
    }

    func testCurveKeepsThePowerEven() {
        for t in stride(from: Float(0), through: 1, by: 0.125) {
            let c = AudioPlayer.crossfadeCurve(t)
            XCTAssertEqual(c.incoming * c.incoming + c.outgoing * c.outgoing, 1, accuracy: 0.0001)
        }
        XCTAssertEqual(AudioPlayer.crossfadeCurve(0).incoming, 0, accuracy: 0.0001)
        XCTAssertEqual(AudioPlayer.crossfadeCurve(0).outgoing, 1, accuracy: 0.0001)
        XCTAssertEqual(AudioPlayer.crossfadeCurve(1).incoming, 1, accuracy: 0.0001)
        XCTAssertEqual(AudioPlayer.crossfadeCurve(1).outgoing, 0, accuracy: 0.0001)
    }
}

/// Which build of YouTube's player script the stream solver reads.
final class PlayerVariantTests: XCTestCase {
    func testTheTVBuildIsTriedFirst() {
        XCTAssertEqual(SigSolver.variants.first, "tv")
        XCTAssertEqual(SigSolver.variants, ["tv", "main"])
    }

    func testVariantAddresses() {
        XCTAssertEqual(SigSolver.variantURL(id: "b485e332", variant: "tv")?.absoluteString,
                       "https://www.youtube.com/s/player/b485e332/tv-player-ias.vflset/tv-player-ias.js")
        XCTAssertEqual(SigSolver.variantURL(id: "b485e332", variant: "main")?.absoluteString,
                       "https://www.youtube.com/s/player/b485e332/player_ias.vflset/en_US/base.js")
    }

    func testAnyPlayerAddressGivesItsVersion() {
        let url = SigSolver.canonicalPlayerURL("/s/player/b485e332/player_ias.vflset/tr_TR/base.js")
        XCTAssertEqual(url.map { SigSolver.playerID($0) }, "b485e332")
    }
}

/// The disk image of a release, for apps installed from it.
final class ReleaseAssetTests: XCTestCase {
    func testTheDiskImageIsFoundByItsName() {
        let release: [String: Any] = ["assets": [
            ["name": "notes.txt", "browser_download_url": "https://example.invalid/notes.txt"],
            ["name": "YT-Music.dmg", "browser_download_url": "https://github.com/o/r/releases/download/v3.2.0/YT-Music.dmg"],
        ]]
        XCTAssertEqual(Updater.dmgAsset(in: release)?.lastPathComponent, "YT-Music.dmg")
    }

    func testTheNewNameComesBeforeTheFormerOne() {
        let release: [String: Any] = ["assets": [
            ["name": "YT-Music.dmg", "browser_download_url": "https://github.com/o/r/releases/download/v3.5.0/YT-Music.dmg"],
            ["name": "neva.dmg", "browser_download_url": "https://github.com/o/r/releases/download/v3.5.0/neva.dmg"],
        ]]
        XCTAssertEqual(Updater.dmgAsset(in: release)?.lastPathComponent, "neva.dmg")
    }

    func testAReleaseWithoutOneHasNone() {
        let capital: [String: Any] = ["assets": [
            ["name": "Neva.dmg", "browser_download_url": "https://github.com/o/r/releases/download/v3.6.0/Neva.dmg"],
        ]]
        XCTAssertEqual(Updater.dmgAsset(in: capital)?.lastPathComponent, "Neva.dmg")
        XCTAssertNil(Updater.dmgAsset(in: ["assets": [] as [[String: Any]]]))
        XCTAssertNil(Updater.dmgAsset(in: [:]))
    }
}

final class LibraryTests: XCTestCase {
    private func item(_ title: String, kind: String = "album", subtitle: String = "",
                      videoId: String? = nil, duration: String? = nil) -> MediaItem {
        MediaItem(uid: title, kind: kind, title: title, subtitle: subtitle, thumbnail: nil, videoId: videoId,
                  browseId: videoId == nil ? "MPRE\(title)" : nil, params: nil, playlistId: nil, artists: [],
                  album: nil, duration: duration, explicit: false, play: nil, wide: false, color: nil)
    }

    func testSortingKeepsYouTubesOrderForRecentlyAdded() {
        let items = [item("Ömür"), item("ahmet"), item("Zeki"), item("Çiçek")]
        XCTAssertEqual(LibrarySort.recent.apply(items).map(\.title), ["Ömür", "ahmet", "Zeki", "Çiçek"])
    }

    func testAToZIgnoresCaseAndReadsNumbersAsNumbers() {
        let items = [item("b"), item("Track 10"), item("A"), item("Track 2")]
        XCTAssertEqual(LibrarySort.az.apply(items).map(\.title), ["A", "b", "Track 2", "Track 10"])
        XCTAssertEqual(LibrarySort.za.apply(items).map(\.title), ["Track 10", "Track 2", "b", "A"])
    }

    func testAReleaseShowsItsYear() {
        XCTAssertEqual(item("x", subtitle: "Single • 2024").releaseYear, "2024")
        XCTAssertEqual(item("x", subtitle: "Albüm • Tarkan • 1997").releaseYear, "1997")
        XCTAssertNil(item("x", subtitle: "EP").releaseYear)
    }

    func testASongNeverShowsAnAlbumNamedLikeAYear() {
        XCTAssertNil(item("Style", kind: "song", subtitle: "Taylor Swift • 1989", videoId: "v1").releaseYear)
    }

    func testTheLastColumnFollowsWhatTheRowsHave() {
        let song = item("s", kind: "song", videoId: "v1", duration: "3:12")
        let bare = item("t", kind: "song", videoId: "v2")
        let single = item("u", subtitle: "Single • 2023")
        XCTAssertEqual(TimeColumn([song, bare]), .duration)
        XCTAssertEqual(TimeColumn([bare, single]), .year)
        XCTAssertEqual(TimeColumn([bare]), .hidden)
    }
}

final class InboxOrderTests: XCTestCase {
    private func item(_ id: String) -> MediaItem {
        MediaItem(uid: id, kind: "video", title: id, subtitle: "", thumbnail: nil, videoId: id, browseId: nil,
                  params: nil, playlistId: nil, artists: [], album: nil, duration: nil, explicit: false,
                  play: nil, wide: true, color: nil)
    }

    func testNewestComesFirstAndTheUndatedLast() {
        let now = Date()
        let items = ["old", "undatedA", "new", "middle", "undatedB"].map(item)
        let dates = ["old": now.addingTimeInterval(-5 * 86_400), "new": now.addingTimeInterval(-3_600),
                     "middle": now.addingTimeInterval(-86_400)]
        XCTAssertEqual(Inbox.newestFirst(items, dates: dates).map(\.uid), ["new", "middle", "old", "undatedA", "undatedB"])
    }

    func testAPublishDateIsReadAsThatDay() {
        let c = Calendar.current
        for text in ["2026-11-20", "2026-11-20T00:00:00-08:00"] {
            let d = Inbox.day(text)
            XCTAssertNotNil(d)
            XCTAssertEqual(d.map { c.component(.day, from: $0) }, 20)
            XCTAssertEqual(d.map { c.component(.month, from: $0) }, 11)
        }
        XCTAssertNil(Inbox.day("dün"))
    }
}

final class ArtistCreditTests: XCTestCase {
    private func parts(_ text: String, _ refs: [(String, String)]) -> [String] {
        ArtistCredit.segments(text, refs.map { ArtistRef(name: $0.0, id: $0.1) })
            .map { $0.artist.map { "[\($0.id)]" } ?? $0.text }
    }

    func testEachArtistLinksApart() {
        XCTAssertEqual(parts("Miss Monique & Paradoks", [("Miss Monique", "UC1"), ("Paradoks", "UC2")]),
                       ["[UC1]", " & ", "[UC2]"])
    }

    func testAWholeLinkIsSplitByTheSongsCredits() {
        // YouTube linked "A & B" to A only; the songs name both.
        XCTAssertEqual(parts("Miss Monique & Paradoks", [("Miss Monique & Paradoks", "UC1"),
                                                         ("Miss Monique", "UC1"), ("Paradoks", "UC2")]),
                       ["[UC1]", " & ", "[UC2]"])
    }

    func testANameInsideAnotherNameStaysWhole() {
        XCTAssertEqual(parts("Katy Perry", [("Katy Perry", "UC1"), ("Kat", "UC2")]), ["[UC1]"])
    }

    func testTextWithoutKnownNamesIsPlain() {
        XCTAssertEqual(parts("Various Artists", [("Someone", "UC1")]), ["Various Artists"])
    }
}

final class ThinPageTests: XCTestCase {
    private func shelf(_ id: String, layout: String = "cards", cards: Int = 10, tracks: Bool = false) -> Shelf {
        let items = (0..<cards).map { i in
            MediaItem(uid: "\(id)\(i)", kind: tracks ? "song" : "video", title: "\(i)", subtitle: "", thumbnail: nil,
                      videoId: "v\(id)\(i)", browseId: nil, params: nil,
                      playlistId: nil, artists: [], album: nil, duration: nil, explicit: false, play: nil,
                      wide: !tracks, color: nil)
        }
        return Shelf(id: id, title: id, strapline: nil, layout: layout, items: items, more: nil, continuation: nil, top: nil)
    }

    func testAPageOfOnlyVideosWrapsThemIntoThreeRows() {
        XCTAssertEqual(ShelfGrid.rows(for: [shelf("videos")]), ["videos": 3])
    }

    func testAChannelWithVideosAndOnePlaylist() {
        // Flavour Trip: a row of videos and a row with a single playlist.
        XCTAssertEqual(ShelfGrid.rows(for: [shelf("videos"), shelf("playlists", cards: 1)]), ["videos": 3])
    }

    func testTwoCardRowsShareTheRoom() {
        let rows = ShelfGrid.rows(for: [shelf("songs", layout: "list", tracks: true), shelf("videos"), shelf("singles")])
        XCTAssertEqual(rows, ["videos": 2, "singles": 2])
    }

    func testAFullPageKeepsItsRowsToScroll() {
        let page = [shelf("songs", layout: "list", tracks: true), shelf("a"), shelf("b"), shelf("c"), shelf("d")]
        XCTAssertEqual(ShelfGrid.rows(for: page), [:])
    }

    func testAShortRowStaysARow() {
        XCTAssertEqual(ShelfGrid.rows(for: [shelf("videos", cards: 4)]), [:])
    }
}

final class CardGridTests: XCTestCase {
    private func items(_ n: Int, wide: Bool) -> [MediaItem] {
        (0..<n).map { i in
            MediaItem(uid: "\(i)", kind: wide ? "video" : "album", title: "\(i)", subtitle: "", thumbnail: nil,
                      videoId: wide ? "v\(i)" : nil, browseId: wide ? nil : "b\(i)", params: nil, playlistId: nil,
                      artists: [], album: nil, duration: nil, explicit: false, play: nil, wide: wide, color: nil)
        }
    }

    func testVideosKeepTheSizeTheyHaveInRowsAndFillTheGrid() {
        let d = Density.forWindow(CGSize(width: 1600, height: 1000))
        let width: CGFloat = 1400
        let m = CardGrid.metrics(items(12, wide: true), width: width, d: d)
        let rowVideo = d.cardMixed * 16 / 9
        XCTAssertGreaterThanOrEqual(m.card, rowVideo.rounded() - 1)      // never smaller than in a row
        XCTAssertLessThan(m.card, rowVideo * 2)                          // nor one huge card
        XCTAssertEqual(m.image, (m.card * 9 / 16).rounded())             // 16:9
        let used = m.card * CGFloat(m.perRow) + d.cardGap * CGFloat(m.perRow - 1)
        XCTAssertEqual(used, width - d.pad * 2, accuracy: CGFloat(m.perRow))  // the row is filled
    }

    func testCoversStaySquare() {
        let d = Density.forWindow(CGSize(width: 1600, height: 1000))
        let m = CardGrid.metrics(items(12, wide: false), width: 1200, d: d)
        XCTAssertEqual(m.image, m.card)
    }
}

final class GreetingTests: XCTestCase {
    func testAHundredDifferentShortLines() {
        let lines = Greeting.lines
        XCTAssertEqual(lines.count, 100)
        XCTAssertEqual(Set(lines.map(\.tr)).count, 100)
        XCTAssertEqual(Set(lines.map(\.en)).count, 100)
        XCTAssertTrue(lines.allSatisfy { $0.tr.count <= 45 && $0.en.count <= 45 && !$0.emoji.isEmpty })
    }

    func testNightLinesWaitForTheNight() {
        let night = Greeting.lines.filter { $0.when == .night }
        XCTAssertFalse(night.isEmpty)
        XCTAssertTrue(night.allSatisfy { !$0.fits(9) && $0.fits(23) && $0.fits(2) })
        XCTAssertTrue(Greeting.lines.filter { $0.when == .morning }.allSatisfy { $0.fits(8) && !$0.fits(21) })
    }
}

final class CountWordingTests: XCTestCase {
    func testOneIsSingular() {
        XCTAssertEqual(M.count(1, "song", "songs"), "1 song")
        XCTAssertEqual(M.count(0, "song", "songs"), "0 songs")
        XCTAssertEqual(M.count(12, "item", "items"), "12 items")
    }
}

/// Episodes and videos: the date gets a column of its own in place of the empty album one.
final class TrackColumnTests: XCTestCase {
    private func episode(_ subtitle: String, album: AlbumRef? = nil) -> MediaItem {
        MediaItem(uid: subtitle, kind: "episode", title: "e", subtitle: subtitle, thumbnail: nil, videoId: "v\(subtitle.count)",
                  browseId: nil, params: nil, playlistId: nil, artists: [], album: album, duration: nil,
                  explicit: false, play: nil, wide: false, color: nil)
    }

    func testCountAndDateAreSplit() {
        let parts = PlayCount.split("12 B görüntüleme • 11 Eyl 2025")
        XCTAssertEqual(parts?.count, "12 B görüntüleme")
        XCTAssertEqual(parts?.date, "11 Eyl 2025")
        XCTAssertNil(PlayCount.split("Technopat"))
    }

    func testThePlayCountLeavesTheArtist() {
        XCTAssertEqual(PlayCount.without("Justice • 4,3 Mn dinlenme"), "Justice")
        XCTAssertEqual(PlayCount.without("4,3 Mn dinlenme"), "")
        XCTAssertEqual(PlayCount.without("Playboi Carti • 2,3 Mn dinlenme"), "Playboi Carti")
    }

    func testEpisodesGetADateColumn() {
        let items = [episode("12 B görüntüleme • 11 Eyl 2025"), episode("6,2 B görüntüleme • 20 Eyl 2023")]
        XCTAssertEqual(ThirdColumn(items), .date)
    }

    func testListsWithAlbumsKeepTheAlbumColumn() {
        let items = [episode("12 B görüntüleme • 11 Eyl 2025", album: AlbumRef(name: "A", id: "MPREx"))]
        XCTAssertEqual(ThirdColumn(items), .album)
    }
}

/// Pasted links: where each kind of YouTube Music and YouTube address leads.
final class LinkRouteTests: XCTestCase {
    func testSongsAndVideos() {
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/watch?v=dQw4w9WgXcQ&si=abc"),
                       .watch(videoId: "dQw4w9WgXcQ", list: nil))
        XCTAssertEqual(LinkRoute.parse("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc&t=42"),
                       .watch(videoId: "dQw4w9WgXcQ", list: "PLabc"))
        XCTAssertEqual(LinkRoute.parse("youtu.be/dQw4w9WgXcQ?si=x"), .watch(videoId: "dQw4w9WgXcQ", list: nil))
        XCTAssertEqual(LinkRoute.parse("https://youtube.com/shorts/dQw4w9WgXcQ"), .watch(videoId: "dQw4w9WgXcQ", list: nil))
        XCTAssertEqual(LinkRoute.parse("  dQw4w9WgXcQ \n"), .watch(videoId: "dQw4w9WgXcQ", list: nil))
    }

    func testPages() {
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/playlist?list=PLabc"), .playlist("PLabc"))
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/playlist?list=RDCLAK5uy_x"), .mix("RDCLAK5uy_x"))
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/browse/MPREb_abc"), .browse(id: "MPREb_abc", kind: "album"))
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/browse/MPSPPLabc"), .browse(id: "MPSPPLabc", kind: "podcast"))
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/channel/UCabc"), .browse(id: "UCabc", kind: "artist"))
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/search?q=tarkan"), .search("tarkan"))
    }

    func testOthersAreAskedOfYouTubeOrRefused() {
        XCTAssertEqual(LinkRoute.parse("https://www.youtube.com/@someone"), .resolve("https://www.youtube.com/@someone"))
        XCTAssertNil(LinkRoute.parse("https://open.spotify.com/track/abc"))
        XCTAssertNil(LinkRoute.parse("merhaba dünya"))
        XCTAssertNil(LinkRoute.parse(""))
    }

    func testTheSearchFieldTakesOnlyRealLinks() {
        XCTAssertNil(LinkRoute.pasted("Metallicaaa"))          // 11 letters: a search
        XCTAssertNil(LinkRoute.pasted("youtube müzik"))
        XCTAssertEqual(LinkRoute.pasted(" https://youtu.be/dQw4w9WgXcQ "), .watch(videoId: "dQw4w9WgXcQ", list: nil))
    }
}

/// The stations' order on the home page: shuffled, the first of the list likelier ahead.
final class StationOrderTests: XCTestCase {
    /// A small seeded generator, so the test gives the same result every time.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testEveryItemStaysOnce() {
        var rng = SplitMix(state: 1)
        let out = PersonalHome.weightedShuffle(Array(0..<12), using: &rng)
        XCTAssertEqual(out.sorted(), Array(0..<12))
    }

    func testTheFirstIsLikelierAheadButNotAlways() {
        var rng = SplitMix(state: 7)
        var firstOfList = 0, lastOfList = 0
        for _ in 0..<2000 {
            let head = PersonalHome.weightedShuffle(Array(0..<10), using: &rng).first
            if head == 0 { firstOfList += 1 }
            if head == 9 { lastOfList += 1 }
        }
        XCTAssertGreaterThan(firstOfList, lastOfList * 2)
        XCTAssertLessThan(firstOfList, 2000)
    }
}

/// "Senin için bildirimler": a release's songs spread among what came after it.
final class NotificationRowTests: XCTestCase {
    func testAReleasesSongsAreSpreadOut() {
        let row = PersonalHome.sprinkle([["A1", "A2", "A3"], ["V1"], ["V2"], ["V3"], ["V4"], ["V5"], ["V6"]])
        XCTAssertEqual(row, ["A1", "V1", "V2", "A2", "V3", "V4", "A3", "V5", "V6"])
    }

    func testSongsLeftOverComeAtTheEnd() {
        XCTAssertEqual(PersonalHome.sprinkle([["V1"], ["A1", "A2", "A3"], ["V2"]]), ["V1", "A1", "V2", "A2", "A3"])
    }
}
