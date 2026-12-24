import Foundation
import XCTest
@testable import Neva

final class ArtistIndexTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func play(_ id: String, _ names: [String], ids: [String] = [],
                      length: Int = 180, heard: Int = 180) -> ListeningProfile.Play {
        ListeningProfile.Play(t: Int(now.timeIntervalSince1970), v: id, ti: id, ar: names, ai: ids,
                          ty: nil, len: length, heard: heard, end: "stop", th: id)
    }

    private func rating(_ id: String, _ status: String) -> ListeningProfile.Rating {
        ListeningProfile.Rating(t: Int(now.timeIntervalSince1970), v: id, s: status)
    }

    func testRankedArtistsKeepOrderAndIndependentLimits() async throws {
        let plays = (0..<320).map { i in
            play("v\(i)", ["Artist \(i)"], ids: i % 7 == 0 ? [] : ["UC\(i)"], heard: 180 - i % 20)
        }
        let profile = ListeningProfile(plays: plays, ratings: [rating("v0", "DISLIKE")], now: now)
        for limit in [30, 300] {
            let expected = profile.recentArtists(limit: limit) + profile.topListened(limit: limit)
            let ranked = try await profile.rankedArtists(limitPerList: limit)
            XCTAssertEqual(ranked.map(\.name), expected.map(\.name))
            XCTAssertEqual(ranked.map(\.id), expected.map(\.id))
            XCTAssertEqual(ranked.map(\.cover), expected.map(\.cover))
        }
    }

    func testCancelledArtistRankingThrows() async throws {
        let profile = ListeningProfile(plays: [], ratings: [], now: now)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await profile.rankedArtists(limitPerList: 300)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled artist ranking returned a result")
        } catch is CancellationError {}
    }

    func testSetWinsListeningButMixStartsWithSong() {
        let p = ListeningProfile(plays: [
            play("song", ["Alpha"], ids: ["song-id"]),
            play("set", ["ALPHA - Topic"], ids: ["set-id"], length: 1800, heard: 900),
            play("only-set", ["Beta"], length: 1200, heard: 700)
        ], ratings: [rating("set", "LIKE"), rating("set", "LIKE")], now: now)
        XCTAssertEqual(p.affinity("Alpha"), 4)
        XCTAssertEqual(p.listened("Alpha"), 1080)
        XCTAssertEqual(p.topArtists(limit: 12).map { $0.seed.videoId }, ["song"])
        XCTAssertEqual(p.topListened(limit: 15).map(\.cover), ["set", "only-set"])
        XCTAssertEqual(p.topListened(limit: 1).first?.id, "set-id")
    }

    func testDislikedArtistConsumesListeningSlotAndMetadataUsesFinalPlay() {
        let p = ListeningProfile(plays: [
            play("blocked", ["Blocked"], length: 800, heard: 800),
            play("updated", ["Old"], ids: ["old-id"]),
            play("updated", ["New", "Guest", "Third"], ids: ["new-id"])
        ], ratings: [rating("blocked", "LIKE"), rating("blocked", "DISLIKE")], now: now)
        XCTAssertTrue(p.topListened(limit: 1).isEmpty)
        let heard = p.topListened(limit: 300)
        XCTAssertEqual(Set(heard.map(\.name)), ["New", "Guest"])
        XCTAssertEqual(heard.first { $0.name == "New" }?.id, "new-id")
        XCTAssertNil(heard.first { $0.name == "Guest" }?.id)
        XCTAssertEqual(Set(p.topArtists(limit: 12).map(\.name)), ["New", "Guest"])
    }

    func testEqualScoresKeepFirstWinnerAndFirstMatchingCredit() {
        let p = ListeningProfile(plays: [
            play("a", ["Artist", "ArtistVEVO"], ids: ["a1", "a2"]),
            play("b", ["Artist", "ArtistVEVO"], ids: ["b1", "b2"])
        ], ratings: [], now: now)
        let first = p.tracks.values.first
        XCTAssertEqual(p.topArtists(limit: 1).first?.seed.videoId, first?.videoId)
        XCTAssertEqual(p.topListened(limit: 1).first?.id, first?.artistIds.first)
    }

    /// Keep the previous full scan as a reference, including its traversal order for ties.
    func testIndexMatchesFullScanAcrossLimitsAndRatings() {
        var plays: [ListeningProfile.Play] = []
        var ratings: [ListeningProfile.Rating] = []
        for i in 0..<90 {
            let id = "song-\(i)"
            let names = ["Artist \(i % 17) Official", "Artist \((i + 1) % 17)", "Third"]
            plays.append(play(id, names, ids: ["first-\(i)", "second-\(i)"],
                              length: i % 6 == 0 ? 1500 : 180, heard: 60 + i))
            if i % 4 == 0 { ratings.append(rating(id, "LIKE")) }
            if i % 7 == 0 { ratings.append(rating(id, "DISLIKE")) }
            if i % 9 == 0 { ratings.append(rating(id, "INDIFFERENT")) }
        }
        let p = ListeningProfile(plays: plays, ratings: ratings, now: now)
        func best(_ key: String, includeSets: Bool) -> ListeningProfile.Track? {
            p.tracks.values.filter { track in
                !track.disliked && (includeSets || !track.isSet) &&
                track.artists.prefix(2).contains { ListeningProfile.key($0) == key }
            }.max { $0.score < $1.score }
        }
        let ranked = p.artistScores.filter { $0.value >= 1 }.sorted { $0.value > $1.value }
        let seeds = ranked.compactMap { best($0.key, includeSets: false)?.videoId }
        for limit in [1, 3, 12, 15, 60, 300] {
            let expected = p.artistSeconds.sorted { $0.value > $1.value }.prefix(limit)
                .compactMap { best($0.key, includeSets: true)?.cover }
            XCTAssertEqual(p.topListened(limit: limit).compactMap(\.cover), expected)
            XCTAssertEqual(p.topArtists(limit: limit).map { $0.seed.videoId }, Array(seeds.prefix(limit)))
        }
    }
}
