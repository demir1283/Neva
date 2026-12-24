import Foundation
import XCTest
import Observation
@testable import Neva

final class CollectionPagingTests: XCTestCase {
    private func song(_ uid: String, _ video: String, _ entry: String? = nil) -> MediaItem {
        MediaItem(uid: uid, kind: .song, title: uid, subtitle: "", thumbnail: nil, videoId: video,
                  browseId: nil, params: nil, playlistId: nil, artists: [], album: nil, duration: nil,
                  explicit: false, play: nil, wide: false, color: nil, setVideoId: entry)
    }

    func testIncrementalColumnsMatchRebuildAfterPagingAndDelayedEdits() {
        let index = CollectionTrackIndex()
        var tracks = [song("a", "1", "entryA")]
        tracks[0].subtitle = "12 views • 2026"
        index.rebuild(tracks)
        func verify() {
            XCTAssertEqual(index.columns.count, tracks.count)
            for width in [640, 641, 700, 701] {
                let fresh = TrackListColumns(tracks, width: .init(CGFloat(width)), showAlbum: true,
                                             showHeader: true, diagnostics: true)
                let updated = TrackListColumns(tracks, width: .init(CGFloat(width)), showAlbum: true,
                                               showHeader: true, diagnostics: true, summary: index.columns)
                XCTAssertEqual(updated.diagnosticKey, fresh.diagnosticKey)
                XCTAssertEqual(updated.timeWidth, fresh.timeWidth)
                XCTAssertEqual(updated.secondShowsPlays, fresh.secondShowsPlays)
            }
        }
        verify()
        index.append([song("skip", "1", "entryA"), song("b", "1", "entryB"), song("c", "2")], to: &tracks)
        verify()
        index.apply(["1": "1:03:00"], to: &tracks) {
            $0.duration = $1
            $0.plays = "100"
            $0.album = AlbumRef(name: "Record", id: "album")
        }
        verify()
        index.apply(["1": "42 dinlenme • 2025"], to: &tracks) {
            $0.duration = ""
            $0.plays = nil
            $0.album = nil
            $0.subtitle = $1
        }
        verify()
        index.apply(["1": "Guest"], to: &tracks) { $0.artists = [ArtistRef(name: $1, id: "g")] }
        verify()
        tracks.removeFirst()
        index.rebuild(tracks)
        verify()
        tracks.removeAll()
        index.rebuild(tracks)
        verify()
    }

    func testMembershipTracksPagesDuplicatesAndRebuilds() {
        let index = CollectionTrackIndex()
        var tracks = [song("a", "1")]
        index.rebuild(tracks)
        let changed = expectation(description: "New page updates the play button")
        let present = withObservationTracking {
            index.contains(videoId: "2")
        } onChange: { changed.fulfill() }
        XCTAssertFalse(present)
        index.append([song("b", "2"), song("c", "2")], to: &tracks)
        wait(for: [changed], timeout: 1)
        XCTAssertTrue(index.contains(videoId: "2"))
        tracks.removeLast()
        index.rebuild(tracks)
        XCTAssertTrue(index.contains(videoId: "2"))
        index.rebuild([])
        XCTAssertFalse(index.contains(videoId: "2"))
    }

    func testOverlapAndRepeatedSongsKeepDistinctPlaylistEntries() {
        let index = CollectionTrackIndex()
        var tracks = [song("a", "1", "entryA"), song("b", "2")]
        index.rebuild(tracks)
        index.append([song("newUID", "1", "entryA"), song("c", "1", "entryC"),
                      song("b", "2"), song("d", "2"), song("d", "2")], to: &tracks)
        XCTAssertEqual(tracks.map(\.id), ["a", "b", "c", "d"])
        let missing = CollectionTrackIndex.missing(in: tracks[1...], excluding: ["1"]) { $0.album == nil }
        XCTAssertEqual(missing, ["2"])
    }

    func testDelayedResultsAfterAppendMoveRemovalAndReset() {
        let index = CollectionTrackIndex()
        var tracks = [song("a", "1"), song("b", "2"), song("c", "3")]
        index.rebuild(tracks)
        index.append([song("d", "1")], to: &tracks)
        tracks.swapAt(0, 1)
        tracks.remove(at: 2)
        index.rebuild(tracks)
        index.apply(["1": "4:00", "3": "2:35"], to: &tracks) { $0.duration = $1 }
        XCTAssertEqual(tracks.map(\.duration), [nil, "4:00", "4:00"])
        tracks = [song("z", "4")]
        index.rebuild(tracks)
        index.apply(["1": "old"], to: &tracks) { $0.duration = $1 }
        XCTAssertNil(tracks[0].duration)
    }

    func testCachedDetailsFillNewCopiesWithoutOverwritingProvidedValues() {
        let details = CollectionDetails()
        details.foundLengths["1"] = "2:50"
        details.foundPlays["1"] = "900"
        details.foundAlbums["1"] = AlbumRef(name: "Record", id: "album")
        var rows = [song("a", "1"), song("b", "1")]
        rows[1].duration = "4:00"
        details.apply(to: &rows, artists: [])
        XCTAssertEqual(rows[0].duration, "2:50")
        XCTAssertEqual(rows[1].duration, "4:00")
        XCTAssertEqual(rows[0].plays, "900")
        XCTAssertEqual(rows[1].album?.id, "album")
    }

    func testFailureRequiresManualRetryAndSuccessResumesPaging() {
        var cursor = CollectionCursor("a")
        cursor.failed()
        XCTAssertNil(cursor.request(manual: false))
        XCTAssertEqual(cursor.request(manual: true), "a")
        cursor.failed()
        XCTAssertEqual(cursor.request(manual: true), "a")
        cursor.advance(to: "b", added: 2)
        XCTAssertEqual(cursor.request(manual: false), "b")
        cursor.advance(to: nil, added: 1)
        XCTAssertNil(cursor.request(manual: true))
    }

    func testEmptyPageAndRepeatedContinuationsCannotLoop() {
        var cursor = CollectionCursor("a")
        cursor.advance(to: "b", added: 0)
        XCTAssertNil(cursor.request(manual: false))
        XCTAssertEqual(cursor.request(manual: true), "b")
        cursor.advance(to: "a", added: 2)
        XCTAssertNil(cursor.request(manual: true))
        cursor = CollectionCursor("c")
        cursor.advance(to: "c", added: 0)
        XCTAssertNil(cursor.request(manual: true))
    }
}
