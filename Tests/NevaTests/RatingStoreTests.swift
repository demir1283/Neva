import Foundation
import XCTest
import Observation
@testable import Neva

final class RatingStoreTests: XCTestCase {
    @MainActor
    private final class Source: CommandSource {
        var statuses: [String] = []
        var beforeReply: (() async throws -> Void)?
        var fail = false
        /// Answers for "playlistIndex", first to last; then the usual one.
        var indexes: [String] = []

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            if let status = args["status"] as? String { statuses.append(status) }
            let callback = beforeReply
            beforeReply = nil
            try await callback?()
            if fail { throw EngineError.notReady }
            let usual = #"{"editable":false,"title":"LM","tracks":[{"v":"a","t":"Song","a":"Artist"}]}"#
            let index = name == "playlistIndex" && !indexes.isEmpty ? indexes.removeFirst() : usual
            return try JSONDecoder().decode(type, from: Data((name == "playlistIndex" ? index : "{}").utf8))
        }
    }

    private func temporaryBase(_ suite: String) throws -> URL {
        let directory = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(directory) }
        return URL(fileURLWithPath: String(cString: directory)).appendingPathComponent(suite)
    }

    private let song = TrackInfo(videoId: "a", title: "Song", artist: "Artist", album: "",
                                 artwork: nil, duration: 180, links: [])

    @MainActor
    func testHiddenRowsObserveOnlyMembershipIncludingDuplicatesAndUndo() {
        let hidden = HiddenContentStore()
        let rows = ["a", "a"].map { id in
            let changed = expectation(description: "Duplicate row")
            withObservationTracking {
                XCTAssertFalse(hidden.isHidden(id))
            } onChange: { changed.fulfill() }
            return changed
        }
        withObservationTracking {
            _ = hidden.isHidden("other")
        } onChange: { XCTFail("Unrelated row invalidated") }
        let list = expectation(description: "Whole list sees insertion")
        withObservationTracking {
            _ = hidden.hiddenKeys
        } onChange: { list.fulfill() }
        hidden.setDisliked("a", true, track: song)
        wait(for: rows + [list], timeout: 1)
        XCTAssertTrue(hidden.isHidden("a"))

        let undo = expectation(description: "Acknowledged undo")
        withObservationTracking {
            _ = hidden.isHidden("a")
        } onChange: { undo.fulfill() }
        hidden.setDisliked("a", false, track: nil)
        wait(for: [undo], timeout: 1)
        XCTAssertFalse(hidden.isHidden("a"))
        XCTAssertTrue(hidden.hiddenKeys.isEmpty)
    }

    @MainActor
    func testNewDescriptionKeepsRowAndFilterStable() async throws {
        let hidden = HiddenContentStore()
        hidden.hide("a", info: nil)
        withObservationTracking {
            _ = hidden.isHidden("a")
            _ = hidden.hiddenKeys
        } onChange: { XCTFail("Metadata changed membership") }
        let info = HiddenContentStore.HiddenInfo(title: "Updated", subtitle: "", thumbnail: nil, date: .distantPast)
        let before = hidden.revision
        hidden.hide("a", info: info)
        XCTAssertTrue(hidden.revision > before)
        let page = try await hidden.page()
        XCTAssertEqual(page.info["a"], info)
    }

    @MainActor
    func testBulkUndoOnlyInvalidatesRemovedRows() {
        let hidden = HiddenContentStore()
        for key in ["a", "b", "keep"] { hidden.hide(key, info: nil) }
        hidden.setDisliked("pending", true, track: nil)
        withObservationTracking {
            _ = hidden.isHidden("pending")
            _ = hidden.isHidden("keep")
            _ = hidden.isHidden("absent")
        } onChange: { XCTFail("Unchanged row invalidated") }
        let rows = ["a", "b"].map { key in
            let changed = expectation(description: "Removed row")
            withObservationTracking {
                _ = hidden.isHidden(key)
            } onChange: { changed.fulfill() }
            return changed
        }
        let list = expectation(description: "Whole list sees bulk removal")
        withObservationTracking {
            _ = hidden.hiddenKeys
        } onChange: { list.fulfill() }
        hidden.retain(["keep"])
        wait(for: rows + [list], timeout: 1)
        XCTAssertEqual(hidden.hiddenKeys, ["keep", "pending"])
    }

    @MainActor
    func testHiddenObservationFollowsAccountReplacement() async throws {
        let hidden = HiddenContentStore()
        try await hidden.activate(.guest)
        hidden.hide("a", info: nil)
        let reset = expectation(description: "Previous membership discarded")
        withObservationTracking {
            XCTAssertTrue(hidden.isHidden("a"))
        } onChange: { reset.fulfill() }
        hidden.resetAccount()
        await fulfillment(of: [reset], timeout: 1)
        XCTAssertFalse(hidden.isHidden("a"))
        try await hidden.activate(.unidentified)
        let again = expectation(description: "New membership observed")
        withObservationTracking {
            _ = hidden.isHidden("a")
        } onChange: { again.fulfill() }
        hidden.hide("a", info: nil)
        await fulfillment(of: [again], timeout: 1)
        XCTAssertTrue(hidden.isHidden("a"))
    }

    @MainActor
    func testDislikeKeepsOriginalTrackAndSerializesUndo() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = Source()
        let base = try temporaryBase(suite)
        defer { ContentPreferenceStore.flush(); try? FileManager.default.removeItem(at: base) }
        let hidden = HiddenContentStore(defaults: defaults, base: base)
        let store = RatingStore(source: source, hidden: hidden)
        let owner = AccountScope(loggedIn: true, handle: "@first")
        try await hidden.activate(owner)
        let undone = expectation(description: "Undo confirmed")
        let original = song
        source.beforeReply = {
            source.beforeReply = {
                XCTAssertTrue(store.disliked.contains("a"))
                let page = try await hidden.page()
                XCTAssertEqual(page.info["a"]?.title, original.title)
                XCTAssertEqual(page.info["a"]?.subtitle, original.artist)
            }
            store.submit("a", .indifferent, track: nil) { undone.fulfill() }
            XCTAssertFalse(store.isDisliked("a"))
        }
        store.submit("a", .dislike, track: original) { XCTFail("Superseded choice") }
        XCTAssertTrue(store.isDisliked("a"))
        XCTAssertTrue(store.disliked.isEmpty)
        await fulfillment(of: [undone], timeout: 2)
        XCTAssertEqual(source.statuses, ["DISLIKE", "INDIFFERENT"])
        hidden.resetAccount()
        try await hidden.activate(owner)
        XCTAssertTrue(hidden.hiddenKeys.isEmpty)
        XCTAssertTrue(store.disliked.isEmpty)
        let key = try XCTUnwrap(owner.key("dislikedVideos"))
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertNil(defaults.object(forKey: "dislikedVideos"))
        XCTAssertFalse(store.isDisliked("a"))
    }

    @MainActor
    func testSQLiteCutoverCleansVerifiedDefaultsAndNeverReimportsRemovedItems() async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let base = try temporaryBase(suite)
        defer {
            ContentPreferenceStore.flush()
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        let owner = AccountScope(loggedIn: true, handle: "@first")
        let key = try XCTUnwrap(owner.key("dislikedVideos"))
        let list = try XCTUnwrap(owner.key("hiddenRecommendations"))
        prefs.set(["old"], forKey: key)
        let first = try XCTUnwrap(ContentPreferenceStore.Snapshot(scope: owner, defaults: prefs))
        try ContentPreferenceStore.migrate(first, base: base)
        // The previous app changed these after the version 1 mirror was created.
        prefs.set(["a"], forKey: key)
        prefs.set(["a", "album"], forKey: list)
        let hidden = HiddenContentStore(defaults: prefs, base: base)
        let source = Source()
        let store = RatingStore(source: source, hidden: hidden)
        try await hidden.activate(owner)
        XCTAssertEqual(store.disliked, ["a"])
        XCTAssertEqual(hidden.hiddenKeys, ["a", "album"])
        XCTAssertNil(prefs.object(forKey: key))
        XCTAssertNil(prefs.object(forKey: list))
        // Simulate an older client writing stale values after cleanup.
        prefs.set(["a"], forKey: key)
        prefs.set(["a", "album"], forKey: list)
        XCTAssertThrowsError(try ContentPreferenceStore.migrate(first, base: base))
        let undo = expectation(description: "Undo committed")
        store.submit("a", .indifferent, track: song) { undo.fulfill() }
        await fulfillment(of: [undo], timeout: 2)
        hidden.remove("album")
        store.resetAccount()
        try await hidden.activate(owner)
        XCTAssertTrue(hidden.hiddenKeys.isEmpty)
        XCTAssertTrue(store.disliked.isEmpty)
        XCTAssertEqual(prefs.stringArray(forKey: key), ["a"])
        XCTAssertEqual(prefs.stringArray(forKey: list), ["a", "album"])

        let added = expectation(description: "New rating committed")
        store.submit("a", .dislike, track: song) { added.fulfill() }
        await fulfillment(of: [added], timeout: 2)
        store.resetAccount()
        try await hidden.activate(owner)
        XCTAssertEqual(hidden.hiddenKeys, ["a"])
        XCTAssertEqual(store.resolvedLike(nil, song), .dislike)
        let restored = try await hidden.page()
        XCTAssertEqual(restored.info["a"]?.title, song.title)
        source.fail = true
        let rejected = expectation(description: "Rejected undo")
        store.onRatingFailure = { rejected.fulfill() }
        store.submit("a", .indifferent, track: song)
        hidden.retain([])
        await fulfillment(of: [rejected], timeout: 2)
        store.resetAccount()
        try await hidden.activate(owner)
        XCTAssertEqual(store.disliked, ["a"])
        XCTAssertEqual(hidden.hiddenKeys, ["a"])
    }

    @MainActor
    func testSQLiteBeyondBothCapsAndBulkRemovalAcrossSwitches() async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let base = try temporaryBase(suite)
        defer {
            ContentPreferenceStore.flush()
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        let a = AccountScope(loggedIn: true, handle: "@first")
        let b = AccountScope(loggedIn: true, handle: "@second")
        let ids = (0..<2500).map(String.init)
        let key = try XCTUnwrap(a.key("dislikedVideos"))
        prefs.set(ids, forKey: key)
        let hidden = HiddenContentStore(defaults: prefs, base: base)
        try await hidden.activate(a)
        hidden.setDisliked("new", true, track: nil)
        let info = HiddenContentStore.HiddenInfo(title: "Ö", subtitle: "S", thumbnail: nil, date: .distantPast)
        hidden.hide("new", info: info)
        hidden.hide("album", info: info)
        try await hidden.activate(b)
        XCTAssertTrue(hidden.hiddenKeys.isEmpty)
        hidden.hide("other", info: nil)
        try await hidden.activate(a)
        XCTAssertEqual(hidden.disliked, Set(ids + ["new"]))
        XCTAssertEqual(hidden.hiddenKeys.count, 2502)
        let matches = try await hidden.page(query: "Ö")
        XCTAssertEqual(matches.info, ["new": info, "album": info])
        hidden.retain([])
        try await hidden.activate(b)
        XCTAssertEqual(hidden.hiddenKeys, ["other"])
        try await hidden.activate(a)
        XCTAssertEqual(hidden.hiddenKeys, hidden.disliked)
        let remaining = try await hidden.page(query: "Ö")
        XCTAssertEqual(remaining.info, ["new": info])
        XCTAssertNil(prefs.object(forKey: key))
    }

    func testHiddenPageHasIndependentBoundedSections() {
        var page = HiddenPage(indices: [.album: 1, .artist: 99])
        for i in 0...(2 * HiddenPage.size) {
            for id in [String(format: "%011d", i), "MPRE\(i)", "PL\(i)", "UC\(i)", "other\(i)"] {
                page.consider(id, query: "", title: nil, subtitle: nil)
            }
        }
        XCTAssertEqual(page.sections.map(\.index), [2, 0, 1, 0, 0, 0])
        XCTAssertEqual(page.keys.count, 4 * HiddenPage.size + 1)
        XCTAssertEqual(page.sections.map { $0.keys.first ?? "" },
                       ["UC\(2 * HiddenPage.size)", "PL0", "MPRE\(HiddenPage.size)", "", "00000000000", "other0"])
    }

    func testSinglesAreToldFromAlbumsByTheirSubtitle() {
        XCTAssertEqual(HiddenKind.of("MPRE1", subtitle: "Single • Artist • 2026"), .single)
        XCTAssertEqual(HiddenKind.of("MPRE1", subtitle: "Artist • EP"), .single)
        XCTAssertEqual(HiddenKind.of("MPRE1", subtitle: "シングル • Artist"), .single)
        XCTAssertEqual(HiddenKind.of("MPRE1", subtitle: "Albüm • Singles Club"), .album)
        XCTAssertEqual(HiddenKind.of("MPRE1"), .album)
        XCTAssertEqual(HiddenKind.of("00000000000", subtitle: "Single"), .song)
    }

    @MainActor
    func testHiddenPagesSearchBoundariesAndLateDescriptions() async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let base = try temporaryBase(suite)
        defer {
            ContentPreferenceStore.flush()
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        let hidden = HiddenContentStore(defaults: prefs, base: base)
        let owner = AccountScope(loggedIn: true, handle: "@first")
        for scope in [AccountScope.guest, owner] {
            try await hidden.activate(scope)
            let ids = (0...HiddenPage.size).map { String(format: "%011d", $0) }
            let info = HiddenContentStore.HiddenInfo(title: "Örnek", subtitle: "Şarkı %_",
                                                    thumbnail: "cover", date: .distantPast)
            for key in ids.reversed() { hidden.hide(key, info: info) }
            hidden.hide("MPRE1", info: nil)
            hidden.hide("MPRE2", info: .init(title: "Yeni", subtitle: "", thumbnail: nil, date: Date()))
            hidden.hide(ids[0], info: nil)
            let first = try await hidden.page()
            XCTAssertEqual(first.keys, ["MPRE2", "MPRE1"] + Array(ids.dropLast()))
            XCTAssertEqual(first.info[ids[0]], info)
            XCTAssertEqual(first.sections.first { $0.kind == .song }?.count, ids.count)
            let next = try await hidden.page(query: " örnek ", indices: [.song: 1])
            XCTAssertEqual(next.keys, [ids.last!])
            let literal = try await hidden.page(query: "şarkı %_")
            XCTAssertEqual(literal.keys, Array(ids.dropLast()))
            let match = try await hidden.page(query: ids.last!)
            XCTAssertEqual(match.keys, [ids.last!])
            hidden.remove(ids.last!)
            let clamped = try await hidden.page(indices: [.song: 1])
            XCTAssertEqual(clamped.keys, first.keys)
            XCTAssertEqual(clamped.sections.first { $0.kind == .song }?.index, 0)
            let token = hidden.revision
            hidden.remove("MPRE1")
            hidden.hide("MPRE1", info: nil)
            hidden.describe("MPRE1", as: info, revision: token)
            let stale = try await hidden.page()
            XCTAssertNil(stale.info["MPRE1"])
            hidden.describe("MPRE1", as: info, revision: hidden.revision)
            let enriched = try await hidden.page()
            XCTAssertEqual(enriched.info["MPRE1"], info)
        }
        let old = hidden.revision
        try await hidden.activate(.unidentified)
        hidden.hide("MPRE1", info: nil)
        hidden.describe("MPRE1", as: .init(title: "Old", subtitle: "", thumbnail: nil, date: Date()), revision: old)
        let current = try await hidden.page()
        XCTAssertTrue(current.info.isEmpty)
    }

    @MainActor
    func testRejectedDislikeRestoresPreviousLike() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = Source()
        source.fail = true
        let store = RatingStore(source: source, defaults: defaults)
        let failed = expectation(description: "Rating rejected")
        store.onRatingFailure = { failed.fulfill() }
        store.submit("a", .dislike, track: song)
        XCTAssertEqual(store.resolvedLike(.like, song), .dislike)
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(store.resolvedLike(.like, song), .like)
        XCTAssertNil(defaults.object(forKey: "dislikedVideos"))
    }

    @MainActor
    func testLegacyOwnerAloneGetsHiddenItemsAndDislikes() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AccountScope(loggedIn: true, handle: "@first")
        let second = AccountScope(loggedIn: true, handle: "@second")
        let info = HiddenContentStore.HiddenInfo(title: "Example", subtitle: "", thumbnail: nil, date: Date())
        defaults.set(["a"], forKey: "dislikedVideos")
        defaults.set(["album"], forKey: "hiddenRecommendations")
        defaults.set(try JSONEncoder().encode(["album": info]), forKey: "hiddenRecommendationInfo")
        MusicChannels(owner: MusicChannels.owner(of: "@first")).save(to: defaults)
        AccountScope.pinLegacyOwner(in: defaults)
        MusicChannels(owner: MusicChannels.owner(of: "@second")).save(to: defaults)
        AccountScope.pinLegacyOwner(in: defaults)
        let source = Source()
        let base = try temporaryBase(suite)
        defer { ContentPreferenceStore.flush(); try? FileManager.default.removeItem(at: base) }
        let hidden = HiddenContentStore(defaults: defaults, base: base)
        let store = RatingStore(source: source, hidden: hidden)
        @MainActor func switchTo(_ scope: AccountScope) async throws {
            scope.migratePreferences(in: defaults)
            store.resetAccount()
            try await hidden.activate(scope)
        }
        for scope in [AccountScope.pending, .guest, .unidentified, second] {
            try await switchTo(scope)
            XCTAssertTrue(hidden.hiddenKeys.isEmpty)
            XCTAssertFalse(store.isDisliked("a"))
        }
        XCTAssertEqual(defaults.stringArray(forKey: "dislikedVideos"), ["a"])
        hidden.hide("other", info: info)
        try await switchTo(first)
        XCTAssertTrue(store.isDisliked("a"))
        XCTAssertEqual(hidden.hiddenKeys, ["a", "album"])
        let imported = try await hidden.page()
        XCTAssertEqual(imported.info["album"], info)
        for key in ["dislikedVideos", "hiddenRecommendations", "hiddenRecommendationInfo"] {
            XCTAssertNil(defaults.object(forKey: key))
        }
        XCTAssertTrue(first.ownsLegacyData(in: defaults))
        hidden.remove("album")
        try await switchTo(second)
        XCTAssertEqual(hidden.hiddenKeys, ["other"])
        XCTAssertEqual(store.resolvedLike(.like, song), .like)
        XCTAssertFalse(store.isDisliked("a"))
        hidden.retain([])
        try await switchTo(first)
        XCTAssertEqual(hidden.hiddenKeys, ["a"])
        XCTAssertTrue(source.statuses.isEmpty)
    }

    @MainActor
    func testUnknownOwnerNeverClaimsOrOverwritesPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["legacy"], forKey: "dislikedVideos")
        AccountScope.pinLegacyOwner(in: defaults)
        MusicChannels(owner: MusicChannels.owner(of: "@second")).save(to: defaults)
        AccountScope.pinLegacyOwner(in: defaults)
        let second = AccountScope(loggedIn: true, handle: "@second")
        second.migratePreferences(in: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: "dislikedVideos"), ["legacy"])
        XCTAssertNil(defaults.object(forKey: try XCTUnwrap(second.key("dislikedVideos"))))
        XCTAssertEqual(AccountScope(loggedIn: true, handle: ""), .unidentified)
        XCTAssertEqual(AccountScope(loggedIn: false, handle: "@second"), .guest)
        XCTAssertNil(AccountScope(loggedIn: true, handle: "fallback").key("dislikedVideos"))
    }

    @MainActor
    func testLateDislikeCannotReachAnotherChannel() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = Source()
        let base = try temporaryBase(suite)
        let hidden = HiddenContentStore(defaults: defaults, base: base)
        let store = RatingStore(source: source, hidden: hidden)
        defer { ContentPreferenceStore.flush(); try? FileManager.default.removeItem(at: base) }
        let first = AccountScope(loggedIn: true, handle: "@first")
        let second = AccountScope(loggedIn: true, handle: "@second")
        try await store.hidden.activate(first)
        let switched = expectation(description: "Switch during write")
        source.beforeReply = {
            store.resetAccount()
            switched.fulfill()
        }
        store.submit("a", .dislike, track: song) { XCTFail("Stale callback") }
        await fulfillment(of: [switched], timeout: 2)
        try await hidden.activate(second)
        XCTAssertFalse(store.isDisliked("a"))
        XCTAssertEqual(store.resolvedLike(.like, song), .like)
    }

    @MainActor
    func testAnswerWithoutSongsIsAskedAgainAndNeverForgetsLikes() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let empty = #"{"editable":false,"title":"","tracks":[],"complete":true,"shape":"messageRenderer"}"#
        let source = Source()
        let store = RatingStore(source: source, defaults: defaults)
        store.indexRetryPause = 0
        source.indexes = [empty]
        await store.refreshLikedIndex()
        XCTAssertEqual(store.resolvedLike(nil, song), .like)
        source.indexes = [empty, empty]
        await store.refreshLikedIndex()
        XCTAssertEqual(store.resolvedLike(nil, song), .like)
    }

    @MainActor
    func testOldIndexCannotReturnAfterAccountReset() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = Source()
        let store = RatingStore(source: source, defaults: defaults)
        await store.refreshLikedIndex()
        XCTAssertEqual(store.resolvedLike(nil, song), .like)
        source.beforeReply = { store.resetAccount() }
        await store.refreshLikedIndex()
        XCTAssertEqual(store.resolvedLike(nil, song), .indifferent)
    }
}
