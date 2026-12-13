import CryptoKit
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
        XCTAssertEqual(AudioSettings.gain(for: 6), 0.251, accuracy: 0.001)    // −12 dB
        XCTAssertEqual(AudioSettings.gain(for: 0), 0.501, accuracy: 0.001)    // −6 dB
        XCTAssertEqual(AudioSettings.gain(for: -3), 0.708, accuracy: 0.001)   // −3 dB
    }

    @MainActor
    func testSongsAtOrBelowTheTargetStay() {
        XCTAssertEqual(AudioSettings.gain(for: -6), 1)
        XCTAssertEqual(AudioSettings.gain(for: -9), 1)
    }

    @MainActor
    func testUnmeasuredSongsCountAsTheReference() {
        XCTAssertEqual(AudioSettings.gain(for: nil), 0.501, accuracy: 0.001)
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
        XCTAssertTrue(AudioSettings.mayCrossfade(from: entry("a", "3:45"), to: entry("b", "4:10"),
                                           repeatOne: false, sleepAtEnd: false))
        XCTAssertTrue(AudioSettings.mayCrossfade(from: entry("a", "3:45", album: "X"), to: entry("b", "4:10", album: "Y"),
                                           repeatOne: false, sleepAtEnd: false))
    }

    @MainActor
    func testNoOverlapWhereTheSongsShouldStayApart() {
        let a = entry("a", "3:45"), b = entry("b", "4:10")
        XCTAssertFalse(AudioSettings.mayCrossfade(from: a, to: b, repeatOne: true, sleepAtEnd: false))
        XCTAssertFalse(AudioSettings.mayCrossfade(from: a, to: b, repeatOne: false, sleepAtEnd: true))
        // Into or out of a long set.
        XCTAssertFalse(AudioSettings.mayCrossfade(from: entry("a", "1:02:00"), to: b, repeatOne: false, sleepAtEnd: false))
        XCTAssertFalse(AudioSettings.mayCrossfade(from: a, to: entry("b", "45:00"), repeatOne: false, sleepAtEnd: false))
        // Very short songs.
        XCTAssertFalse(AudioSettings.mayCrossfade(from: entry("a", "0:20"), to: b, repeatOne: false, sleepAtEnd: false))
        // Consecutive songs of one album.
        XCTAssertFalse(AudioSettings.mayCrossfade(from: entry("a", "3:45", album: "X"), to: entry("b", "4:10", album: "X"),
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

    func testTheSignatureIsTheImageNamePlusSig() {
        let release: [String: Any] = ["assets": [
            ["name": "neva.dmg", "browser_download_url": "https://github.com/o/r/releases/download/v3.7.0/neva.dmg"],
            ["name": "neva.dmg.sig", "browser_download_url": "https://github.com/o/r/releases/download/v3.7.0/neva.dmg.sig"],
            ["name": "YT-Music.dmg.sig", "browser_download_url": "https://github.com/o/r/releases/download/v3.7.0/YT-Music.dmg.sig"],
        ]]
        let dmg = Updater.dmgAsset(in: release)!
        XCTAssertEqual(Updater.signatureAsset(for: dmg, in: release)?.lastPathComponent, "neva.dmg.sig")
        let unsigned: [String: Any] = ["assets": [
            ["name": "neva.dmg", "browser_download_url": "https://github.com/o/r/releases/download/v3.6.0/neva.dmg"],
        ]]
        XCTAssertNil(Updater.signatureAsset(for: Updater.dmgAsset(in: unsigned)!, in: unsigned))
    }
}

/// Updates are installed only when the image matches its signature (UpdateSignature).
final class UpdateSignatureTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private let image = Data("a disk image".utf8)

    private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    func testASignedImagePasses() throws {
        let signature = try key.signature(for: image).base64EncodedString()
        XCTAssertTrue(UpdateSignature.isValid(image, signature: signature, publicKey: publicKey))
        // As the .sig file has it, with a line break at the end.
        XCTAssertTrue(UpdateSignature.isValid(image, signature: signature + "\n", publicKey: publicKey))
    }

    func testAChangedImageFails() throws {
        let signature = try key.signature(for: image).base64EncodedString()
        XCTAssertFalse(UpdateSignature.isValid(Data("a disk imagE".utf8), signature: signature, publicKey: publicKey))
    }

    func testAnotherKeysSignatureFails() throws {
        let other = Curve25519.Signing.PrivateKey()
        let signature = try other.signature(for: image).base64EncodedString()
        XCTAssertFalse(UpdateSignature.isValid(image, signature: signature, publicKey: publicKey))
    }

    func testGarbageFails() {
        XCTAssertFalse(UpdateSignature.isValid(image, signature: "", publicKey: publicKey))
        XCTAssertFalse(UpdateSignature.isValid(image, signature: "not base64!", publicKey: publicKey))
        XCTAssertFalse(UpdateSignature.isValid(image, signature: Data(count: 64).base64EncodedString(), publicKey: publicKey))
        XCTAssertFalse(UpdateSignature.isValid(image, signature: "AAAA", publicKey: ""))
    }

    /// The key built into the app is a real Ed25519 public key (32 bytes).
    func testTheEmbeddedKeyIsSet() {
        XCTAssertTrue(UpdateSignature.isConfigured, "UpdateSignature.publicKey is empty or not a 32-byte key")
    }
}

/// The request gate: what is retried, and after how long.
final class RequestGateTests: XCTestCase {
    private func request(_ url: String, _ method: String) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = method
        return r
    }

    func testOnlyReadsAreRetried() {
        XCTAssertTrue(RequestGate.isRead(request("https://music.youtube.com/youtubei/v1/browse?prettyPrint=false", "POST")))
        XCTAssertTrue(RequestGate.isRead(request("https://music.youtube.com/youtubei/v1/next", "POST")))
        XCTAssertTrue(RequestGate.isRead(request("https://i.ytimg.com/vi/x/hq.jpg", "GET")))
        XCTAssertFalse(RequestGate.isRead(request("https://music.youtube.com/youtubei/v1/like/like", "POST")))
        XCTAssertFalse(RequestGate.isRead(request("https://music.youtube.com/youtubei/v1/browse/edit_playlist", "POST")))
        XCTAssertFalse(RequestGate.isRead(request("https://music.youtube.com/youtubei/v1/subscription/subscribe", "POST")))
    }

    func testHighPriorityGoesBeforeWaitingNormalOnes() {
        var line = RequestGate.WaitList<String>()
        line.push("photo1", .normal)
        line.push("photo2", .normal)
        line.push("home", .high)
        XCTAssertEqual(line.pop(), "home")
        XCTAssertEqual(line.pop(), "photo1")
        XCTAssertEqual(line.pop(), "photo2")
        XCTAssertNil(line.pop())
    }

    func testANormalOneGoesAfterFourHighInARow() {
        var line = RequestGate.WaitList<String>()
        line.push("n", .normal)
        for i in 1...6 { line.push("h\(i)", .high) }
        XCTAssertEqual((0..<7).compactMap { _ in line.pop() }, ["h1", "h2", "h3", "h4", "n", "h5", "h6"])
    }

    func testCommandsInTheBackgroundLine() {
        XCTAssertEqual(RequestGate.Priority.of(command: "channelPhotos"), .normal)
        XCTAssertEqual(RequestGate.Priority.of(command: "playlistIndex"), .normal)
        XCTAssertEqual(RequestGate.Priority.of(command: "more"), .normal)
        XCTAssertEqual(RequestGate.Priority.of(command: "watchQueue"), .high)
        XCTAssertEqual(RequestGate.Priority.of(command: "home"), .high)
        XCTAssertEqual(RequestGate.Priority.of(command: "distributors"), .high)
        XCTAssertEqual(RequestGate.Priority.of(command: "rate"), .high)
    }

    /// The gate itself: with its one place taken, a high request asked for after a normal
    /// one still gets the place first.
    func testTheGateLetsHighPriorityThroughFirst() async {
        let gate = RequestGate(perHost: 1)
        await gate.acquire("h", .high)                       // the place is taken
        let order = Order()
        let normal = Task { await gate.acquire("h", .normal); await order.add("normal"); await gate.release("h") }
        while await gate.waitingCount("h") < 1 { await Task.yield() }
        let high = Task { await gate.acquire("h", .high); await order.add("high"); await gate.release("h") }
        while await gate.waitingCount("h") < 2 { await Task.yield() }
        await gate.release("h")
        await normal.value
        await high.value
        let got = await order.items
        XCTAssertEqual(got, ["high", "normal"])
    }

    private actor Order {
        private(set) var items: [String] = []
        func add(_ s: String) { items.append(s) }
    }

    func testTheWaitGrowsAndHonorsRetryAfter() {
        XCTAssertEqual(RequestGate.delay(attempt: 0, retryAfter: nil, jitter: 0), 1)
        XCTAssertEqual(RequestGate.delay(attempt: 1, retryAfter: nil, jitter: 0), 2)
        XCTAssertEqual(RequestGate.delay(attempt: 1, retryAfter: nil, jitter: 0.25), 2.5)
        XCTAssertEqual(RequestGate.delay(attempt: 0, retryAfter: "3", jitter: 0), 3)
        XCTAssertNil(RequestGate.delay(attempt: 0, retryAfter: "120", jitter: 0))
        // A date instead of seconds: the usual wait.
        XCTAssertEqual(RequestGate.delay(attempt: 0, retryAfter: "Wed, 21 Oct 2026 07:28:00 GMT", jitter: 0), 1)
    }
}

final class LibraryTests: XCTestCase {
    private func item(_ title: String, kind: MediaKind = .album, subtitle: String = "",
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
        XCTAssertNil(item("Style", kind: .song, subtitle: "Taylor Swift • 1989", videoId: "v1").releaseYear)
    }

    func testTheLastColumnFollowsWhatTheRowsHave() {
        let song = item("s", kind: .song, videoId: "v1", duration: "3:12")
        let bare = item("t", kind: .song, videoId: "v2")
        let single = item("u", subtitle: "Single • 2023")
        XCTAssertEqual(TimeColumn([song, bare]), .duration)
        XCTAssertEqual(TimeColumn([bare, single]), .year)
        XCTAssertEqual(TimeColumn([bare]), .hidden)
    }
}

final class InboxOrderTests: XCTestCase {
    private func item(_ id: String) -> MediaItem {
        MediaItem(uid: id, kind: .video, title: id, subtitle: "", thumbnail: nil, videoId: id, browseId: nil,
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
    private func shelf(_ id: String, layout: ShelfLayout = .cards, cards: Int = 10, tracks: Bool = false) -> Shelf {
        let items = (0..<cards).map { i in
            MediaItem(uid: "\(id)\(i)", kind: tracks ? .song : .video, title: "\(i)", subtitle: "", thumbnail: nil,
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
        let rows = ShelfGrid.rows(for: [shelf("songs", layout: .list, tracks: true), shelf("videos"), shelf("singles")])
        XCTAssertEqual(rows, ["videos": 2, "singles": 2])
    }

    func testAFullPageKeepsItsRowsToScroll() {
        let page = [shelf("songs", layout: .list, tracks: true), shelf("a"), shelf("b"), shelf("c"), shelf("d")]
        XCTAssertEqual(ShelfGrid.rows(for: page), [:])
    }

    func testAShortRowStaysARow() {
        XCTAssertEqual(ShelfGrid.rows(for: [shelf("videos", cards: 4)]), [:])
    }
}

final class CardGridTests: XCTestCase {
    private func items(_ n: Int, wide: Bool) -> [MediaItem] {
        (0..<n).map { i in
            MediaItem(uid: "\(i)", kind: wide ? .video : .album, title: "\(i)", subtitle: "", thumbnail: nil,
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
        MediaItem(uid: subtitle, kind: .episode, title: "e", subtitle: subtitle, thumbnail: nil, videoId: "v\(subtitle.count)",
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
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/browse/MPREb_abc"), .browse(id: "MPREb_abc", kind: .album))
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/browse/MPSPPLabc"), .browse(id: "MPSPPLabc", kind: .podcast))
        XCTAssertEqual(LinkRoute.parse("https://music.youtube.com/channel/UCabc"), .browse(id: "UCabc", kind: .artist))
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

@MainActor
final class NewReleasesVarietyTests: XCTestCase {
    private func release(_ title: String, by artists: [String], uid: String? = nil) -> MediaItem {
        MediaItem(uid: uid ?? "\(title)|\(artists)", kind: .album, title: title, subtitle: "Single • 2026",
                  thumbnail: nil, videoId: nil, browseId: "MPRE\(uid ?? title)", params: nil, playlistId: nil,
                  artists: artists.map { ArtistRef(name: $0, id: "UC\($0)") }, album: nil, duration: nil,
                  explicit: false, play: nil, wide: false, color: nil)
    }

    func testEditionsAreTheSameRelease() {
        let a = release("Grand Theft Auto VI: The Album", by: ["Grand Theft Auto VI"])
        let b = release("Grand Theft Auto VI: The Album (Deluxe Edition)", by: ["Grand Theft Auto VI"])
        XCTAssertEqual(NewReleases.releaseKey(a), NewReleases.releaseKey(b))
        let c = release("5AM", by: ["Omnya"], uid: "1"), d = release("5AM", by: ["Omnya"], uid: "2")
        XCTAssertEqual(NewReleases.releaseKey(c), NewReleases.releaseKey(d))
    }

    func testOtherVersionsAreOtherReleases() {
        let a = release("Lost", by: ["Cassian"])
        XCTAssertNotEqual(NewReleases.releaseKey(a), NewReleases.releaseKey(release("Lost (Extended Mix)", by: ["Cassian"])))
        XCTAssertNotEqual(NewReleases.releaseKey(a), NewReleases.releaseKey(release("Lost (Remix)", by: ["Cassian"])))
        XCTAssertNotEqual(NewReleases.releaseKey(a), NewReleases.releaseKey(release("Lost", by: ["Someone Else"])))
    }

    func testNoArtistTwiceSideBySide() {
        let items = [release("A1", by: ["A"]), release("A2", by: ["A"]), release("B1", by: ["B"]),
                     release("A3", by: ["A"]), release("C1", by: ["C"])]
        XCTAssertEqual(NewReleases.spread(items).map(\.title), ["A1", "B1", "A2", "C1", "A3"])
    }

    func testAtMostTwoPerArtist() {
        let items = [release("A1", by: ["A"]), release("A2", by: ["A"]), release("X", by: ["B", "A"]),
                     release("B1", by: ["B"])]
        XCTAssertEqual(NewReleases.capped(items, perArtist: 2).map(\.title), ["A1", "A2", "B1"])
    }
}

/// Kinds, row layouts and ratings are typed in Swift but stay plain strings in JSON: the
/// bridge's answers and saved queues read as before, and an unknown value is kept.
final class ModelCodingTests: XCTestCase {
    private func item(kind: String) throws -> MediaItem {
        let json = #"{"uid":"u","kind":"\#(kind)","title":"t","subtitle":"","artists":[],"explicit":false,"wide":false}"#
        return try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
    }

    func testAKindIsAPlainString() throws {
        let song = try item(kind: "song")
        XCTAssertEqual(song.kind, .song)
        let json = String(decoding: try JSONEncoder().encode(song), as: UTF8.self)
        XCTAssertTrue(json.contains(#""kind":"song""#), json)
        XCTAssertEqual(try item(kind: "artistradio").kind, .artistRadio)
        XCTAssertEqual("\(song.kind)", "song")
    }

    func testAnUnknownKindIsKept() throws {
        let odd = try item(kind: "something_new")
        XCTAssertEqual(odd.kind.rawValue, "something_new")
        XCTAssertNotEqual(odd.kind, .song)
    }

    func testARatingInASavedQueue() throws {
        let json = #"{"index":0,"title":"t","subtitle":"","duration":"3:00","selected":false,"like":"DISLIKE"}"#
        let entry = try JSONDecoder().decode(QueueEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.like, .dislike)
        let back = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        XCTAssertTrue(back.contains(#""like":"DISLIKE""#), back)
    }

    func testRepeatGoesOffAllOne() {
        XCTAssertEqual(RepeatMode.off.next, .all)
        XCTAssertEqual(RepeatMode.all.next, .one)
        XCTAssertEqual(RepeatMode.one.next, .off)
    }
}

/// The account's stream, read from the data script's answer, with a stand-in for the
/// script (BridgeTransport): no JavaScript and no network.
final class SignedStreamTests: XCTestCase {
    private actor CannedBridge: BridgeTransport {
        private(set) var calls: [(name: String, args: String)] = []
        let answer: String
        init(_ answer: String) { self.answer = answer }
        func call(_ name: String, argsJSON: String, priority: RequestGate.Priority) async throws -> String {
            calls.append((name, argsJSON))
            return answer
        }
    }

    private static func format(_ itag: Int, bitrate: Int, drc: Bool = false, isDefault: Bool = true) -> String {
        #"{"itag":\#(itag),"mimeType":"audio/mp4","bitrate":\#(bitrate),"averageBitrate":\#(bitrate),"#
            + #""url":"https://media.example.invalid/videoplayback?itag=\#(itag)&expire=1999999999","cipher":null,"#
            + #""approxDurationMs":"200000","initRange":[0,631],"indexRange":[632,1199],"#
            + #""drc":\#(drc),"isDefault":\#(isDefault),"loudnessDb":null}"#
    }

    private static func answer(status: String = "OK", reason: String = "", videoId: String = "abc",
                               formats: [String]) -> String {
        #"{"status":"\#(status)","reason":"\#(reason)","videoId":"\#(videoId)","length":200,"hls":null,"#
            + #""sabr":false,"loudnessDb":-6.5,"formats":[\#(formats.joined(separator: ","))]}"#
    }

    @MainActor
    func testTheBestPlainAudioIsChosen() async throws {
        let bridge = CannedBridge(Self.answer(formats: [
            Self.format(140, bitrate: 130_000),
            Self.format(141, bitrate: 260_000),
            Self.format(141, bitrate: 270_000, drc: true),        // dynamic range compressed: skipped
            Self.format(251, bitrate: 300_000, isDefault: false), // another language: skipped
        ]))
        let stream = try await StreamResolver.resolveSigned(videoId: "abc", bridge: bridge, playerJS: nil, sts: 20_000)
        XCTAssertEqual(stream.label, "AAC 256 kbps (Premium)")
        XCTAssertEqual(stream.url.query?.contains("itag=141"), true)
        XCTAssertEqual(stream.duration, 200, accuracy: 0.01)
        XCTAssertEqual(stream.initRange, 0...631)
        XCTAssertEqual(stream.indexRange, 632...1199)
        XCTAssertEqual(stream.loudnessDb, -6.5)
        XCTAssertEqual(stream.source, "signed")
        let calls = await bridge.calls
        XCTAssertEqual(calls.map(\.name), ["playerData"])
        XCTAssertTrue(calls.first?.args.contains(#""videoId":"abc""#) == true)
        XCTAssertTrue(calls.first?.args.contains(#""sts":20000"#) == true)
    }

    @MainActor
    func testAnUnplayableSongSaysWhy() async {
        let bridge = CannedBridge(Self.answer(status: "LOGIN_REQUIRED", reason: "Sign in to confirm", formats: []))
        do {
            _ = try await StreamResolver.resolveSigned(videoId: "abc", bridge: bridge, playerJS: nil, sts: nil)
            XCTFail("an unplayable answer was accepted")
        } catch StreamError.unplayable(let reason) {
            XCTAssertEqual(reason, "Sign in to confirm")
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    @MainActor
    func testAnotherVideosAnswerIsRefused() async {
        let bridge = CannedBridge(Self.answer(videoId: "zzz", formats: [Self.format(140, bitrate: 130_000)]))
        do {
            _ = try await StreamResolver.resolveSigned(videoId: "abc", bridge: bridge, playerJS: nil, sts: nil)
            XCTFail("another video's stream was accepted")
        } catch StreamError.unplayable {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    @MainActor
    func testNoUsableFormat() async {
        let bridge = CannedBridge(Self.answer(formats: [Self.format(141, bitrate: 270_000, drc: true)]))
        do {
            _ = try await StreamResolver.resolveSigned(videoId: "abc", bridge: bridge, playerJS: nil, sts: nil)
            XCTFail("a compressed-only answer was accepted")
        } catch StreamError.noFormat {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}

/// The play queue's rules (QueueStore): what the listener adds, removes and clears.
final class QueueStoreTests: XCTestCase {
    private func entry(_ id: String) -> QueueEntry {
        QueueEntry(index: 0, title: id, subtitle: "", duration: "3:00", thumbnail: nil, selected: false, videoId: id)
    }

    private func store(_ ids: [String], at index: Int = 0) -> QueueStore {
        var q = QueueStore()
        q.items = ids.map(entry)
        q.index = index
        return q
    }

    private func ids(_ q: QueueStore) -> [String] { q.items.compactMap(\.videoId) }

    func testAddedSongsQueueUpAfterEachOther() {
        var q = store(["a", "b", "c"])
        XCTAssertEqual(q.enqueue([entry("x")], next: false), 1)
        XCTAssertEqual(q.enqueue([entry("y")], next: false), 2)
        XCTAssertEqual(q.enqueue([entry("z")], next: true), 1)
        XCTAssertEqual(ids(q), ["a", "z", "x", "y", "b", "c"])
        XCTAssertEqual(q.addedEnd, 4)
        XCTAssertNotNil(q.items[1].added)
        XCTAssertNotEqual(q.items[1].added, q.items[2].added)
    }

    func testNothingIsAddedWithoutACurrentSong() {
        var q = QueueStore()
        XCTAssertNil(q.enqueue([entry("x")], next: true))
        XCTAssertTrue(q.items.isEmpty)
    }

    func testOnlyUpcomingSongsCanBeRemoved() {
        var q = store(["a", "b", "c"], at: 1)
        XCTAssertNil(q.remove(at: 0))
        XCTAssertNil(q.remove(at: 1))
        XCTAssertEqual(q.remove(at: 2)?.videoId, "c")
        XCTAssertFalse(q.hasUpcoming)
    }

    func testClearingStopsTheListFromFillingIn() {
        var q = store(["a", "b", "c", "d"], at: 1)
        q.continuation = "token"
        XCTAssertEqual(q.clearUpcoming(), 2)
        XCTAssertEqual(ids(q), ["a", "b"])
        XCTAssertNil(q.continuation)
        XCTAssertTrue(q.upNextCleared)
        XCTAssertTrue(q.isAtLast)
    }

    func testShuffleKeepsTheCurrentAndAddedSongsInPlace() {
        var q = store(["a"] + (1...20).map { "s\($0)" })
        q.enqueue([entry("x")], next: true)
        XCTAssertTrue(q.shuffleUpcoming())
        XCTAssertEqual(Array(ids(q).prefix(2)), ["a", "x"])
        XCTAssertEqual(Set(ids(q)), Set(["a", "x"] + (1...20).map { "s\($0)" }))
        var single = store(["a"])
        XCTAssertFalse(single.shuffleUpcoming())
    }

    func testADislikedSongLeavesWhatComesUp() {
        var q = store(["d", "a", "d", "b", "d"], at: 1)
        XCTAssertTrue(q.dropUpcoming(videoId: "d"))
        XCTAssertEqual(ids(q), ["d", "a", "b"])
        XCTAssertEqual(q.index, 1)
        XCTAssertFalse(q.dropUpcoming(videoId: "zzz"))
    }

    func testDislikedSongsAreLeftOutButTheAskedOneStays() {
        let list = ["a", "d", "b", "d"].map(entry)
        let (out, at) = QueueStore.withoutDisliked(list, keep: 3, disliked: ["d"])
        XCTAssertEqual(out.compactMap(\.videoId), ["a", "b", "d"])
        XCTAssertEqual(at, 2)
        let (same, first) = QueueStore.withoutDisliked(list, keep: nil, disliked: [])
        XCTAssertEqual(same.count, 4)
        XCTAssertEqual(first, 0)
    }

    func testTheSnapshotNumbersAndMarksTheCurrentSong() {
        let snap = store(["a", "b", "c"], at: 1).snapshot
        XCTAssertEqual(snap.map(\.index), [0, 1, 2])
        XCTAssertEqual(snap.map(\.selected), [false, true, false])
    }

    func testAListThatIsNotARadioIsLeftInItsOrder() {
        var q = store(["a"])
        q.appendUpcoming(["b", "c"].map(entry), disliked: [], curate: true)
        XCTAssertEqual(ids(q), ["a", "b", "c"])
    }
}

/// The library's pure rules (LibraryStore): which list an item belongs in, which
/// playlists the index reads, and which of mine hold a song.
final class LibraryStoreTests: XCTestCase {
    private func item(_ id: String, kind: MediaKind, playlistId: String? = nil) -> MediaItem {
        MediaItem(uid: id, kind: kind, title: id, subtitle: "", thumbnail: nil, videoId: nil, browseId: id,
                  params: nil, playlistId: playlistId, artists: [], album: nil, duration: nil, explicit: false,
                  play: nil, wide: false, color: nil)
    }

    private func indexed(_ id: String, title: String, editable: Bool, videos: Set<String>,
                         keys: Set<String> = []) -> IndexedPlaylist {
        IndexedPlaylist(id: id, title: title, thumbnail: nil, editable: editable, videos: videos, keys: keys)
    }

    func testEachKindHasItsList() {
        XCTAssertEqual(LibraryStore.list(for: item("MPREb_1", kind: .album)), .albums)
        XCTAssertEqual(LibraryStore.list(for: item("VLPL1", kind: .playlist)), .playlists)
        XCTAssertEqual(LibraryStore.list(for: item("UC1", kind: .artist)), .artists)
        XCTAssertEqual(LibraryStore.list(for: item("MPSP1", kind: .podcast)), .podcasts)
        XCTAssertNil(LibraryStore.list(for: item("v", kind: .song)))
    }

    func testTheIndexReadsMyListsNotLikedSavedOrMixes() {
        let lists = [item("VLPLmine", kind: .playlist), item("VLLM", kind: .playlist), item("VLSE", kind: .playlist),
                     item("VLRDmix", kind: .playlist), item("x", kind: .playlist, playlistId: "PLother")]
        XCTAssertEqual(LibraryStore.indexedIDs(lists).map(\.id), ["PLmine", "PLother"])
    }

    func testOnlyMyEditableListsCountWhenKnown() {
        let index = ["a": indexed("a", title: "B list", editable: true, videos: ["v1"]),
                     "b": indexed("b", title: "A list", editable: true, videos: []),
                     "c": indexed("c", title: "Someone's", editable: false, videos: ["v1"])]
        XCTAssertEqual(LibraryStore.own(index).map(\.id), ["b", "a"])
        XCTAssertEqual(LibraryStore.playlists(in: index, containing: "v1", title: "", artist: "").map(\.id), ["a"])
        // None editable (not known yet): all of them count.
        let unknown = ["c": indexed("c", title: "Someone's", editable: false, videos: ["v1"])]
        XCTAssertEqual(LibraryStore.own(unknown).map(\.id), ["c"])
    }

    func testTheSameSongUnderAnotherIdIsFound() {
        let key = IndexedPlaylist.key(title: "Innerbloom (Official Video)", artist: "RÜFÜS DU SOL")!
        let index = ["a": indexed("a", title: "Mine", editable: true, videos: ["song-id"], keys: [key])]
        let found = LibraryStore.playlists(in: index, containing: "video-id", title: "Innerbloom", artist: "RÜFÜS DU SOL")
        XCTAssertEqual(found.map(\.id), ["a"])
    }
}

/// Counting what was heard of a play, and the stretches reported to YouTube (ListenProgress).
final class ListenProgressTests: XCTestCase {
    private func progress(at start: Double = 0) -> ListenProgress {
        let e = QueueEntry(index: 0, title: "t", subtitle: "", duration: "3:00", thumbnail: nil, selected: false, videoId: "v")
        return ListenProgress(videoId: "v", entry: e, radio: false, startAt: start)
    }

    func testNormalPlaybackCountsAsHeard() {
        var p = progress()
        for t in stride(from: 0.5, through: 12, by: 0.5) { XCTAssertNil(p.note(t)) }
        XCTAssertEqual(p.heard, 12, accuracy: 0.001)
        XCTAssertTrue(p.wantsReport)
        p.requested = true
        XCTAssertFalse(p.wantsReport)
    }

    func testASeekIsNotHeardAndStartsANewStretch() {
        var p = progress()
        _ = p.note(1); _ = p.note(2)
        XCTAssertNil(p.note(60))                 // no report open yet: nothing to send
        XCTAssertEqual(p.heard, 2, accuracy: 0.001)
        XCTAssertEqual(p.segmentStart, 60)
        p.session = "s"
        _ = p.note(61); _ = p.note(62)
        XCTAssertEqual(p.note(10), ListenProgress.Stretch(session: "s", st: 60, et: 62))
        XCTAssertEqual(p.segmentStart, 10)
    }

    func testUnderASecondIsNotReported() {
        var p = progress(at: 5)
        p.session = "s"
        XCTAssertNil(p.flush(to: 5.5))
        XCTAssertEqual(p.flush(to: 7), ListenProgress.Stretch(session: "s", st: 5.5, et: 7))
    }

    func testAReportIsDueEveryMinuteOnceOpen() {
        var p = progress()
        let start = Date()
        p.lastFlush = start
        XCTAssertFalse(p.reportDue(now: start.addingTimeInterval(120)))   // no report open
        p.session = "s"
        XCTAssertFalse(p.reportDue(now: start.addingTimeInterval(59)))
        XCTAssertTrue(p.reportDue(now: start.addingTimeInterval(60)))
    }

    func testFinishedAtTheEndOrWithinFiveSeconds() {
        var p = progress()
        p.lastPos = 176
        XCTAssertTrue(p.finished(.skip, length: 180))
        p.lastPos = 170
        XCTAssertFalse(p.finished(.skip, length: 180))
        XCTAssertTrue(p.finished(.done, length: 0))
        XCTAssertFalse(p.finished(.stop, length: 0))
    }
}

/// The listener's sound settings (AudioSettings), with a stand-in for the player.
final class AudioSettingsTests: XCTestCase {
    @MainActor
    private final class FakePlayer: AudioControls {
        var volume: Double = 100
        var isMuted = false
        var crossfade: Double = 0
        var gains: [Float] = []
        var cancels = 0
        func setGain(_ value: Float, smoothly: Bool) { gains.append(value) }
        func fadeOut(over seconds: Double, then done: @escaping () -> Void) { done() }
        func cancelFade() { cancels += 1 }
    }

    @MainActor
    private func settings(volume: Double? = nil) -> AudioSettings {
        let defaults = UserDefaults(suiteName: "neva-tests-\(UUID().uuidString)")!
        if let volume { defaults.set(volume, forKey: "volume") }
        return AudioSettings(defaults: defaults)
    }

    @MainActor
    func testTheSavedVolumeIsUsedAndGivenToThePlayer() {
        let s = settings(volume: 40)
        let p = FakePlayer()
        s.attach(p)
        XCTAssertEqual(s.volume, 40)
        XCTAssertEqual(p.volume, 40)
        XCTAssertFalse(p.isMuted)
    }

    @MainActor
    func testVolumeStaysInRangeAndUnmutes() {
        let s = settings()
        let p = FakePlayer()
        s.attach(p)
        s.toggleMute()
        XCTAssertTrue(s.muted)
        XCTAssertTrue(p.isMuted)
        s.setVolume(150)
        XCTAssertEqual(s.volume, 100)
        XCTAssertFalse(s.muted)
        XCTAssertFalse(p.isMuted)
        s.setVolume(-5)
        XCTAssertEqual(s.volume, 0)
        XCTAssertEqual(p.volume, 0)
        s.setVolume(0.3)                       // too small a change to matter
        XCTAssertEqual(s.volume, 0)
    }

    @MainActor
    func testTheEndOfSongTimerStopsOnce() {
        let s = settings()
        s.sleepAtEndOfSong()
        XCTAssertEqual(s.sleepTimer, .endOfSong)
        XCTAssertTrue(s.endOfSongReached())
        XCTAssertEqual(s.sleepTimer, .off)
        XCTAssertFalse(s.endOfSongReached())
    }

    @MainActor
    func testATimedSleepCanBeCancelled() {
        let s = settings()
        let p = FakePlayer()
        s.attach(p)
        s.sleep(after: 30)
        XCTAssertEqual(s.sleepMinutes, 30)
        if case .at = s.sleepTimer {} else { XCTFail("no timed sleep") }
        s.cancelSleep()
        XCTAssertEqual(s.sleepTimer, .off)
        XCTAssertNil(s.sleepMinutes)
        XCTAssertGreaterThanOrEqual(p.cancels, 2)
    }

    @MainActor
    func testLevelingFollowsThePlayingSong() {
        let s = settings()
        let p = FakePlayer()
        s.attach(p)
        let gain = s.gain(forSong: 6)
        XCTAssertEqual(gain, AudioSettings.gain(for: 6))
        s.levelingChanged()
        XCTAssertEqual(p.gains.last, gain)
    }
}

/// One piece of work per key at a time (NewReleases.followed: the home page and the bell
/// ask at the same moment when the app opens).
@MainActor
final class InFlightTests: XCTestCase {
    private final class Counter {
        var runs = 0
    }

    private func work(_ counter: Counter, value: Int, nanoseconds: UInt64 = 50_000_000) -> @MainActor () async -> Int {
        {
            counter.runs += 1
            try? await Task.sleep(nanoseconds: nanoseconds)
            return value
        }
    }

    func testAskingTwiceAtOnceRunsTheWorkOnce() async {
        let flight = InFlight<Int>()
        let counter = Counter()
        async let a = flight.run("followed", work(counter, value: 1))
        async let b = flight.run("followed", work(counter, value: 2))
        let (x, y) = await (a, b)
        XCTAssertEqual(counter.runs, 1)
        XCTAssertEqual(x, y)
        XCTAssertEqual(flight.count, 0)
    }

    func testOnceDoneItRunsAgain() async {
        let flight = InFlight<Int>()
        let counter = Counter()
        _ = await flight.run("followed", work(counter, value: 1, nanoseconds: 0))
        _ = await flight.run("followed", work(counter, value: 1, nanoseconds: 0))
        XCTAssertEqual(counter.runs, 2)
    }

    func testOtherKeysRunApart() async {
        let flight = InFlight<Int>()
        let counter = Counter()
        async let a = flight.run("a", work(counter, value: 1))
        async let b = flight.run("b", work(counter, value: 2))
        let (x, y) = await (a, b)
        XCTAssertEqual(counter.runs, 2)
        XCTAssertEqual([x, y], [1, 2])
    }

    func testCancellingStopsTheWorkAndForgetsIt() async {
        let flight = InFlight<Bool>()
        async let stopped = flight.run("followed") {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return Task.isCancelled
        }
        // Lets the run start before it is cancelled.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(flight.count, 1)
        flight.cancelAll()
        XCTAssertEqual(flight.count, 0)
        let wasStopped = await stopped
        XCTAssertTrue(wasStopped)
    }
}

/// The home page in steps: the first from the account's YouTube Music home and what the Mac
/// has, without anything else; the later steps add rows and keep the first ones.
@MainActor
final class ProgressiveHomeTests: XCTestCase {
    private func song(_ i: Int) -> MediaItem {
        MediaItem(uid: "s\(i)", kind: .song, title: "Song \(i)", subtitle: "Artist \(i)", thumbnail: nil,
                  videoId: "v\(i)", browseId: nil, params: nil, playlistId: nil,
                  artists: [ArtistRef(name: "Artist \(i)", id: "UCartist\(i)")], album: nil, duration: "3:00",
                  explicit: false, play: nil, wide: false, color: nil)
    }

    private func card(_ id: String, kind: MediaKind, playlistId: String? = nil) -> MediaItem {
        MediaItem(uid: id, kind: kind, title: id, subtitle: "", thumbnail: nil, videoId: nil,
                  browseId: kind == .playlist ? "VL\(playlistId ?? id)" : "MPRE\(id)", params: nil, playlistId: playlistId,
                  artists: [], album: nil, duration: nil, explicit: false, play: nil, wide: false, color: nil)
    }

    private func phaseOne() -> PersonalHome.Parts {
        let quick = Shelf(id: "yt-quick", title: "Hızlı seçimler", strapline: nil, layout: .list,
                          items: (0..<12).map(song), more: nil, continuation: nil, top: nil)
        let albums = Shelf(id: "yt-albums", title: "Albümler", strapline: nil, layout: .cards,
                           items: (0..<8).map { card("album\($0)", kind: .album) }, more: nil, continuation: nil, top: nil)
        let music = BrowsePage(header: nil, chips: [], sections: [quick, albums], continuation: nil)
        return PersonalHome.Parts(music: music, profile: ListeningProfile(plays: [], ratings: [], now: Date()),
                                  subs: [], ownerName: "Ayşe Y.", seed: 42)
    }

    private func ids(_ page: BrowsePage?) -> [String] { page?.sections.map(\.id) ?? [] }

    func testTheFirstStepNeedsOnlyTheAccountsHome() {
        let first = PersonalHome.assemble(phaseOne())
        XCTAssertNotNil(first)
        XCTAssertTrue(ids(first).contains("yt-quick"))
        XCTAssertTrue(ids(first).contains("yt-albums"))
        for later in ["home-notifications", "home-editorial", "home-releases"] {
            XCTAssertFalse(ids(first).contains(later), later)
        }
    }

    func testFollowedArtistsComeWithTheSecondStep() {
        let parts = phaseOne()
        XCTAssertTrue(parts.subs.isEmpty)
        let first = PersonalHome.assemble(parts)
        var full = parts
        full.subs = (0..<8).map { i in
            MediaItem(uid: "artist\(i)", kind: .artist, title: "Followed \(i)", subtitle: "", thumbnail: "https://example.com/\(i).jpg",
                      videoId: nil, browseId: "UCfollowed\(i)", params: nil, playlistId: nil, artists: [], album: nil,
                      duration: nil, explicit: false, play: nil, wide: false, color: nil)
        }
        let second = PersonalHome.assemble(full)
        XCTAssertFalse(ids(first).contains("home-artists"))
        XCTAssertTrue(ids(second).contains("home-artists"))
        XCTAssertEqual(ids(second).filter { ids(first).contains($0) }, ids(first))
    }

    func testPicksDecidedInTimeShowInTheFirstStep() {
        var parts = phaseOne()
        let picks = (0..<5).map { card("pick\($0)", kind: .album) }
        parts.picks = picks
        parts.pickArtists = ["pick0": ["UCa"]]
        parts.photos = ["UCa": "https://example.com/a.jpg"]
        let row = PersonalHome.assemble(parts)?.sections.first { $0.id == "home-picks" }
        XCTAssertEqual(row?.items.map(\.uid), picks.map(\.uid))
        XCTAssertEqual(row?.items.first?.avatar, "https://example.com/a.jpg")
    }

    func testLaterStepsAddRowsAndKeepTheFirstOnesInOrder() {
        let parts = phaseOne()
        let first = PersonalHome.assemble(parts)
        var full = parts
        full.editorial = (0..<20).map { card("list\($0)", kind: .playlist, playlistId: "RDCLAK5uy_\($0)") }
        full.picks = Array(full.editorial.prefix(10))
        full.followedNew = (0..<6).map { card("new\($0)", kind: .album) }
        full.noteItems = (100..<103).map(song)
        let second = PersonalHome.assemble(full)

        for added in ["home-notifications", "home-editorial", "home-releases", "home-picks"] {
            XCTAssertTrue(ids(second).contains(added), added)
        }
        // Every row of the first step is still there, in the same order.
        XCTAssertEqual(ids(second).filter { ids(first).contains($0) }, ids(first))
        // The same draw: the quick picks don't reshuffle while their sources stay the same.
        let quickBefore = first?.sections.first { $0.id == "yt-quick" }?.items.map(\.uid)
        let quickAfter = second?.sections.first { $0.id == "yt-quick" }?.items.map(\.uid)
        XCTAssertEqual(quickBefore, quickAfter)
    }
}

/// Which channels are music channels, kept a week for the account (the bell).
final class MusicChannelsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        suite = "neva-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testAnAnswerIsKeptAWeek() {
        let now = Date()
        var channels = MusicChannels(owner: "a")
        channels.set("UC1", true, at: now)
        channels.set("UC2", false, at: now)
        XCTAssertEqual(channels.music("UC1", at: now.addingTimeInterval(6 * 86_400)), true)
        XCTAssertEqual(channels.music("UC2", at: now.addingTimeInterval(6 * 86_400)), false)
        XCTAssertNil(channels.music("UC1", at: now.addingTimeInterval(8 * 86_400)))
        XCTAssertNil(channels.music("UC3", at: now))
    }

    func testOnlyTheLatestThreeHundredAreKept() {
        let now = Date()
        var channels = MusicChannels(owner: "a")
        for i in 0..<350 { channels.set("UC\(i)", true, at: now.addingTimeInterval(Double(i))) }
        let kept = channels.pruned(at: now.addingTimeInterval(400))
        XCTAssertEqual(kept.entries.count, MusicChannels.limit)
        XCTAssertNil(kept.entries["UC0"])
        XCTAssertNotNil(kept.entries["UC349"])
    }

    func testKeptForTheSameAccountOnly() {
        let me = MusicChannels.owner(of: "@me"), other = MusicChannels.owner(of: "@other")
        var channels = MusicChannels(owner: me)
        channels.set("UC1", true, at: Date())
        channels.save(to: defaults)
        XCTAssertEqual(MusicChannels.load(for: me, from: defaults).music("UC1", at: Date()), true)
        XCTAssertTrue(MusicChannels.load(for: other, from: defaults).entries.isEmpty)
        MusicChannels.forget(in: defaults)
        XCTAssertTrue(MusicChannels.load(for: me, from: defaults).entries.isEmpty)
    }

    func testNothingIsWrittenWithoutAnAccountAndTheHandleIsNotWrittenDown() {
        var unknown = MusicChannels(owner: MusicChannels.owner(of: nil))
        unknown.set("UC1", true, at: Date())
        unknown.save(to: defaults)
        XCTAssertNil(defaults.data(forKey: MusicChannels.defaultsKey))
        let owner = MusicChannels.owner(of: "@me")
        XCTAssertEqual(owner.count, 64)
        XCTAssertFalse(owner.contains("me"))
    }
}

/// Waiting for a task a little, not more (the home page's picks in its first step).
@MainActor
final class TaskDeadlineTests: XCTestCase {
    func testAValueInTimeIsGiven() async {
        let task = Task { @MainActor in 7 }
        let value = await task.value(within: 1)
        XCTAssertEqual(value, 7)
    }

    func testTooLateIsNilAndTheTaskGoesOn() async {
        let task = Task { @MainActor () -> Int in
            try? await Task.sleep(nanoseconds: 300_000_000)
            return 7
        }
        let early = await task.value(within: 0.05)
        XCTAssertNil(early)
        let later = await task.value
        XCTAssertEqual(later, 7)
    }

    func testCancellingTheWaitEndsItAtOnce() async {
        let slow = Task { () -> Int in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return 7
        }
        let started = Date()
        let waiting = Task { await slow.value(within: 5) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        waiting.cancel()
        let result = await waiting.value
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        slow.cancel()
    }
}

/// The player bar's sharing: the sites' addresses keep the whole text and link.
final class SharingTests: XCTestCase {
    func testTextAndLinkAreEncodedWhole() {
        let link = Sharing.songLink("abc_123")
        XCTAssertEqual(link, "https://music.youtube.com/watch?v=abc_123")
        let text = Sharing.text(title: "Aşk & Barış + #1", artist: "Sezen Aksu")
        XCTAssertEqual(text, "Aşk & Barış + #1 — Sezen Aksu")

        let x = Sharing.url(.x, text: text, link: link)?.absoluteString
        XCTAssertEqual(x, "https://x.com/intent/tweet?text=A%C5%9Fk%20%26%20Bar%C4%B1%C5%9F%20%2B%20%231%20%E2%80%94%20Sezen%20Aksu"
                       + "&url=https%3A%2F%2Fmusic.youtube.com%2Fwatch%3Fv%3Dabc_123")
        let whatsApp = Sharing.url(.whatsApp, text: text, link: link)
        XCTAssertEqual(whatsApp?.host, "wa.me")
        XCTAssertEqual(URLComponents(url: whatsApp!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       text + " " + link)
        let telegram = Sharing.url(.telegram, text: text, link: link)
        let items = URLComponents(url: telegram!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "url" }?.value, link)
        XCTAssertEqual(items.first { $0.name == "text" }?.value, text)
    }

    func testNoArtistNoDash() {
        XCTAssertEqual(Sharing.text(title: "Song", artist: ""), "Song")
    }
}

/// Which sites the data script may reach, and where the account's cookies and signature go.
final class SecurityHostTests: XCTestCase {
    func testGoogleHosts() {
        for host in ["music.youtube.com", ".youtube.com", "youtube.com", "google.com", "suggestqueries.google.com", "WWW.YouTube.COM"] {
            XCTAssertTrue(YTAuth.isGoogleHost(host), host)
        }
        for host in ["youtube.com.example.net", "notyoutube.com", "google.com.evil", "evilgoogle.com", "", "."] {
            XCTAssertFalse(YTAuth.isGoogleHost(host), host)
        }
    }

    func testTheSignatureGoesToYouTubeOnly() {
        XCTAssertTrue(YTAuth.isYouTubeAuthHost("music.youtube.com"))
        XCTAssertTrue(YTAuth.isYouTubeAuthHost("www.youtube.com"))
        XCTAssertFalse(YTAuth.isYouTubeAuthHost("www.1001tracklists.com"))
        XCTAssertFalse(YTAuth.isYouTubeAuthHost("accounts.google.com"))
        XCTAssertFalse(YTAuth.isYouTubeAuthHost("youtube.com.evil.example"))
    }

    func testBridgeAddresses() {
        let allowed = [
            "https://music.youtube.com/youtubei/v1/browse",
            "https://www.youtube.com/youtubei/v1/next",
            "https://suggestqueries.google.com/complete/search?q=a",
            "https://www.1001tracklists.com/search/result.php",
            "https://1001tracklists.com/tracklist/abc/",
        ]
        for a in allowed { XCTAssertTrue(YTAuth.isAllowedBridgeURL(URL(string: a)!), a) }
        let refused = [
            "http://music.youtube.com/youtubei/v1/browse",
            "file:///tmp/page.html",
            "https://www.1001tracklists.com@evil.example/",
            "https://evil.example/youtube.com",
            "https://tracklists.com.evil.example/",
        ]
        for a in refused { XCTAssertFalse(YTAuth.isAllowedBridgeURL(URL(string: a)!), a) }
    }

    func testTheSignInSheetStaysOnWebPages() {
        XCTAssertTrue(YTAuth.isAllowedLoginURL(URL(string: "https://accounts.google.com/signin")!))
        XCTAssertTrue(YTAuth.isAllowedLoginURL(URL(string: "https://sso.example.com/login")!))
        XCTAssertTrue(YTAuth.isAllowedLoginURL(URL(string: "about:blank")!))
        for a in ["http://accounts.google.com/", "file:///tmp/x.html", "data:text/html,hi", "javascript:alert(1)", "someapp://open"] {
            XCTAssertFalse(YTAuth.isAllowedLoginURL(URL(string: a)!), a)
        }
    }
}

/// The updater opens and downloads only GitHub's addresses.
final class UpdaterSecurityTests: XCTestCase {
    func testGitHubAddresses() {
        for a in ["https://github.com/demir1283/Neva/releases/tag/v3.6.0",
                  "https://github.com/demir1283/Neva/releases/download/v3.6.0/neva.dmg",
                  "https://objects.githubusercontent.com/x", "https://release-assets.githubusercontent.com/x"] {
            XCTAssertTrue(Updater.isTrustedGitHubURL(URL(string: a)!), a)
        }
        for a in ["http://github.com/demir1283/Neva", "file:///Applications/Neva.app", "https://github.com.evil.example/x",
                  "https://evilgithubusercontent.com/x", "https://githubusercontent.com.evil.example/x", "someapp://github.com"] {
            XCTAssertFalse(Updater.isTrustedGitHubURL(URL(string: a)!), a)
        }
    }

    func testAnAssetOffGitHubIsIgnored() {
        let release: [String: Any] = ["assets": [
            ["name": "neva.dmg", "browser_download_url": "https://evil.example/neva.dmg"],
        ]]
        XCTAssertNil(Updater.dmgAsset(in: release))
    }
}

/// The saved stream solver: a safe file name, and a check of what is read back.
final class SigSolverSecurityTests: XCTestCase {
    func testPlayerIds() {
        XCTAssertTrue(SigSolver.isSafePlayerID("a1b2c3d4"))
        XCTAssertTrue(SigSolver.isSafePlayerID("0123456789abcdef"))
        for id in ["", "a1b2c3", "..", "../a1b2c3d4", "a1b2/c3d4", "-123456789", "a1b2c3d4e5f6a7b8c9", "a1b2c3dz"] {
            XCTAssertFalse(SigSolver.isSafePlayerID(id), id)
        }
    }

    func testAnIdFromAnotherAddressIsStableAndSafe() {
        let url = URL(string: "https://www.youtube.com/s/other/base.js")!
        XCTAssertEqual(SigSolver.playerID(url), SigSolver.playerID(url))
        XCTAssertTrue(SigSolver.isSafePlayerID(SigSolver.playerID(url)))
        XCTAssertEqual(SigSolver.playerID(URL(string: "https://www.youtube.com/s/player/a1b2c3d4/base.js")!), "a1b2c3d4")
    }

    func testAChangedSolverDoesNotMatch() {
        let code = "var n = function (a) { return a; };"
        let hex = SigSolver.digest(code)
        XCTAssertTrue(SigSolver.solverDigestMatches(code, hex))
        XCTAssertTrue(SigSolver.solverDigestMatches(code, hex.uppercased()))
        XCTAssertFalse(SigSolver.solverDigestMatches(code + " ", hex))
        XCTAssertFalse(SigSolver.solverDigestMatches(code, ""))
    }
}

/// Addresses the app opens or writes into a playlist.
final class LinkAndPlaylistSecurityTests: XCTestCase {
    func testSetlistLinks() {
        XCTAssertTrue(LyricsCenter.isSetlistLink(URL(string: "https://www.1001tracklists.com/tracklist/2abc/some-set.html")!))
        for a in ["http://www.1001tracklists.com/tracklist/2abc/", "https://evil.example/tracklist/2abc/",
                  "https://www.1001tracklists.com/dj/someone/", "someapp://www.1001tracklists.com/tracklist/x"] {
            XCTAssertFalse(LyricsCenter.isSetlistLink(URL(string: a)!), a)
        }
    }

    func testStreamAddressesForThePlaylist() {
        XCTAssertTrue(DashToHLS.isPlaylistSafe(URL(string: "https://rr3---sn-abc.googlevideo.com/videoplayback?id=1&itag=140")!))
        for a in ["http://rr3---sn-abc.googlevideo.com/videoplayback", "https://evil.example/videoplayback",
                  "https://googlevideo.com.evil.example/videoplayback"] {
            XCTAssertFalse(DashToHLS.isPlaylistSafe(URL(string: a)!), a)
        }
        // A line break or a quote never reaches the playlist (Foundation may refuse or
        // encode such an address; either way it isn't written as it is).
        for raw in ["https://rr3---sn-abc.googlevideo.com/videoplayback?x=\"y", "https://rr3---sn-abc.googlevideo.com/a\nb"] {
            guard let u = URL(string: raw) else { continue }
            let text = u.absoluteString
            XCTAssertFalse(DashToHLS.isPlaylistSafe(u) && (text.contains("\"") || text.contains("\n")), raw)
        }
    }

    func testOEmbedAddress() {
        let url = YTMusic.oEmbedURL(videoId: "dQw4w9WgXcQ")
        XCTAssertEqual(url?.host, "www.youtube.com")
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        XCTAssertEqual(items.first { $0.name == "url" }?.value, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertNil(YTMusic.oEmbedURL(videoId: "abc&x=1"))
        XCTAssertNil(YTMusic.oEmbedURL(videoId: "dQw4w9WgXc"))
        XCTAssertFalse(YTMusic.isVideoId("dQw4w9WgX/Q"))
    }
}
