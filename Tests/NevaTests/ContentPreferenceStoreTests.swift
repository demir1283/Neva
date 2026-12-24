import Foundation
import SQLite3
import XCTest
@testable import Neva

final class ContentPreferenceStoreTests: XCTestCase {
    private typealias Store = ContentPreferenceStore
    private let a = AccountScope.member(String(repeating: "a", count: 64))
    private let b = AccountScope.member(String(repeating: "b", count: 64))

    private func isolated(_ test: (UserDefaults, URL) throws -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        // SQLite NOFOLLOW rejects the macOS /var alias even for a fresh test file.
        let directory = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(directory) }
        let base = URL(fileURLWithPath: String(cString: directory)).appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        try test(defaults, base)
    }

    private func query(_ url: URL, _ sql: String) throws -> Int {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw Store.Failure.wrongDatabase
        }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw Store.Failure.verification }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return Int(sqlite3_column_int64(stmt, 0))
        case SQLITE_DONE: return 0
        default: throw Store.Failure.verification
        }
    }

    @MainActor
    private func isolatedAccount(_ test: (UserDefaults, URL) async throws -> Void) async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(directory) }
        let base = URL(fileURLWithPath: String(cString: directory)).appendingPathComponent(suite)
        defer {
            Store.flush()
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: base)
        }
        try await test(prefs, base)
    }

    @MainActor
    func testExistingSQLiteCleanupRechecksSourceAndScope() async throws {
        try await isolatedAccount { prefs, base in
            let key = a.key("dislikedVideos")!
            let list = a.key("hiddenRecommendations")!
            let info = a.key("hiddenRecommendationInfo")!
            let other = b.key("dislikedVideos")!
            let marker = a.key("contentPreferencesCleanupV2")!
            prefs.set(["track"], forKey: key)
            prefs.set(["track"], forKey: list)
            prefs.set(Data("{}".utf8), forKey: info)
            prefs.set(["other"], forKey: other)
            prefs.set(["unowned"], forKey: "dislikedVideos")
            prefs.set(["keep"], forKey: a.key("inboxSeen")!)
            // Interrupt after commit, before the active session authorizes cleanup.
            let loaded = try await Store.load(a, defaults: prefs, base: base)
            loaded?.finishCleanup(in: prefs, scope: b)
            XCTAssertFalse(prefs.bool(forKey: marker))
            XCTAssertEqual(prefs.stringArray(forKey: key), ["track"])
            prefs.set(["changed"], forKey: list)
            loaded?.finishCleanup(in: prefs, scope: a)
            XCTAssertNotNil(prefs.object(forKey: info))
            let store = HiddenContentStore(defaults: prefs, base: base)
            try await store.activate(a)
            XCTAssertEqual(store.hiddenKeys, ["track"])
            XCTAssertEqual(prefs.stringArray(forKey: list), ["changed"])
            XCTAssertFalse(prefs.bool(forKey: marker))
            prefs.set(Data([0]), forKey: info)
            store.resetAccount()
            try await store.activate(a)
            XCTAssertEqual(store.disliked, ["track"])
            XCTAssertEqual(prefs.data(forKey: info), Data([0]))
            prefs.set(["track"], forKey: list)
            prefs.set(Data("{}".utf8), forKey: info)
            store.resetAccount()
            try await store.activate(a)
            for name in [key, list, info] { XCTAssertNil(prefs.object(forKey: name)) }
            XCTAssertTrue(prefs.bool(forKey: marker))
            XCTAssertEqual(prefs.stringArray(forKey: other), ["other"])
            XCTAssertEqual(prefs.stringArray(forKey: "dislikedVideos"), ["unowned"])
            XCTAssertEqual(prefs.stringArray(forKey: a.key("inboxSeen")!), ["keep"])
        }
    }

    @MainActor
    func testCleanupRefusesConflictingGlobalCopyAndWrongDatabase() async throws {
        try await isolatedAccount { prefs, base in
            let key = a.key("dislikedVideos")!
            let marker = a.key("contentPreferencesCleanupV2")!
            prefs.set(String(repeating: "a", count: 64), forKey: "legacyAccountOwner")
            prefs.set(["different"], forKey: "dislikedVideos")
            prefs.set(["track"], forKey: key)
            let snapshot = try XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs))
            let url = try Store.migrate(snapshot, base: base)
            let store = HiddenContentStore(defaults: prefs, base: base)
            try await store.activate(a)
            XCTAssertEqual(store.disliked, ["track"])
            XCTAssertEqual(prefs.stringArray(forKey: "dislikedVideos"), ["different"])
            XCTAssertEqual(prefs.stringArray(forKey: key), ["track"])
            prefs.set(["track"], forKey: "dislikedVideos")
            store.resetAccount()
            _ = try query(url, "UPDATE import_state SET owner='other'")
            do {
                try await store.activate(a)
                XCTFail("Foreign owner accepted")
            } catch Store.Failure.wrongDatabase {}
            XCTAssertFalse(prefs.bool(forKey: marker))
            XCTAssertEqual(prefs.stringArray(forKey: key), ["track"])
            try Data(repeating: 1, count: 512).write(to: url, options: .atomic)
            do {
                try await store.activate(a)
                XCTFail("Corrupt database accepted")
            } catch {}
            XCTAssertEqual(prefs.stringArray(forKey: "dislikedVideos"), ["track"])
            XCTAssertEqual(prefs.stringArray(forKey: key), ["track"])
            XCTAssertFalse(prefs.bool(forKey: marker))
        }
    }

    @MainActor
    func testInterruptedCutoverAndFailedIntegrityCheckPreserveDefaults() async throws {
        try await isolatedAccount { prefs, base in
            let key = a.key("dislikedVideos")!
            let marker = a.key("contentPreferencesCleanupV2")!
            prefs.set(["track"], forKey: key)
            let snapshot = try XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs))
            let url = try Store.migrate(snapshot, base: base)
            _ = try query(url, """
                CREATE TRIGGER interrupt BEFORE UPDATE ON import_state
                BEGIN SELECT RAISE(ABORT,'stop'); END
                """)
            let store = HiddenContentStore(defaults: prefs, base: base)
            do {
                try await store.activate(a)
                XCTFail("Interrupted migration accepted")
            } catch Store.Failure.sqlite(_) {}
            XCTAssertEqual(try query(url, "PRAGMA user_version"), 1)
            XCTAssertFalse(prefs.bool(forKey: marker))
            XCTAssertEqual(prefs.stringArray(forKey: key), ["track"])
            _ = try query(url, "DROP TRIGGER interrupt")
            // Keep the preference rows readable and identical, but violate a
            // foreign key elsewhere in this temporary database.
            _ = try query(url, "CREATE TABLE parent (id INTEGER PRIMARY KEY)")
            _ = try query(url, "CREATE TABLE child (id INTEGER REFERENCES parent(id))")
            _ = try query(url, "INSERT INTO child VALUES (1)")
            try await store.activate(a)
            XCTAssertEqual(store.disliked, ["track"])
            XCTAssertEqual(try query(url, "PRAGMA user_version"), 2)
            XCTAssertFalse(prefs.bool(forKey: marker))
            XCTAssertEqual(prefs.stringArray(forKey: key), ["track"])
            store.resetAccount()
            _ = try query(url, "INSERT INTO parent VALUES (1)")
            try await store.activate(a)
            XCTAssertTrue(prefs.bool(forKey: marker))
            XCTAssertNil(prefs.object(forKey: key))
            XCTAssertEqual(store.disliked, ["track"])
        }
    }

    @MainActor
    private func damaged(_ base: URL) throws -> [String] {
        let folder = base.appendingPathComponent("accounts").appendingPathComponent(String(repeating: "a", count: 64))
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".damaged-") }
    }

    /// Opens like the app does: strict first, then the recovery.
    @MainActor
    private func start(_ store: HiddenContentStore) async throws {
        do { try await store.activate(a) } catch { try await store.recover(a, after: error) }
    }

    @MainActor
    func testMissingDatabaseAfterCleanupStartsEmptyAndSaves() async throws {
        try await isolatedAccount { prefs, base in
            prefs.set(true, forKey: a.key("contentPreferencesCleanupV2")!)
            prefs.set(["stale"], forKey: a.key("dislikedVideos")!)
            let store = HiddenContentStore(defaults: prefs, base: base)
            var seen: [HiddenContentStore.Recovery] = []
            store.onRecovery = { seen.append($0) }
            try await start(store)
            XCTAssertEqual(seen, [.startedOver])
            XCTAssertTrue(store.hiddenKeys.isEmpty)
            store.hide("new", info: nil)
            store.resetAccount()
            try await store.activate(a)
            XCTAssertEqual(store.hiddenKeys, ["new"])
            XCTAssertTrue(try damaged(base).isEmpty)
        }
    }

    @MainActor
    func testDamagedDatabaseIsKeptAsideAndDefaultsImportedAgain() async throws {
        try await isolatedAccount { prefs, base in
            prefs.set(["track"], forKey: a.key("dislikedVideos")!)
            let url = try Store.migrate(XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs)), base: base)
            let bytes = Data(repeating: 1, count: 512)
            try bytes.write(to: url, options: .atomic)
            let store = HiddenContentStore(defaults: prefs, base: base)
            try await start(store)
            XCTAssertEqual(store.disliked, ["track"])
            let kept = try damaged(base)
            XCTAssertEqual(kept.count, 1)
            XCTAssertEqual(try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(kept[0])), bytes)
        }
    }

    @MainActor
    func testNewerDatabaseIsLeftAloneForThisSession() async throws {
        try await isolatedAccount { prefs, base in
            prefs.set(["track"], forKey: a.key("dislikedVideos")!)
            let url = try Store.migrate(XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs)), base: base)
            _ = try query(url, "PRAGMA user_version=9")
            let store = HiddenContentStore(defaults: prefs, base: base)
            var seen: [HiddenContentStore.Recovery] = []
            store.onRecovery = { seen.append($0) }
            try await start(store)
            XCTAssertEqual(seen, [.temporary])
            XCTAssertEqual(store.disliked, ["track"])
            XCTAssertEqual(try query(url, "PRAGMA user_version"), 9)
            XCTAssertTrue(try damaged(base).isEmpty)
        }
    }

    @MainActor
    func testUnclaimedRecordsJoinTheAccountThatClaimsThem() async throws {
        try await isolatedAccount { prefs, base in
            AccountScope.pinLegacyOwner(in: prefs)
            XCTAssertFalse(a.canClaimLegacyData(in: prefs))
            prefs.set(["old", "both"], forKey: "dislikedVideos")
            prefs.set(["local"], forKey: "hiddenRecommendations")
            prefs.set(Data([0]), forKey: "hiddenRecommendationInfo")
            for scope in [AccountScope.pending, .guest, .unidentified] {
                XCTAssertFalse(scope.canClaimLegacyData(in: prefs))
            }
            b.declineLegacyData(in: prefs)
            XCTAssertFalse(b.canClaimLegacyData(in: prefs))
            XCTAssertTrue(a.canClaimLegacyData(in: prefs))
            let store = HiddenContentStore(defaults: prefs, base: base)
            try await store.activate(a)
            store.hide("both", info: nil)
            try await store.claimLegacy()
            a.claimLegacyOwnership(in: prefs)
            XCTAssertEqual(store.hiddenKeys, ["old", "both", "local"])
            XCTAssertEqual(store.disliked, ["old"])
            for name in ["dislikedVideos", "hiddenRecommendations", "hiddenRecommendationInfo"] {
                XCTAssertNil(prefs.object(forKey: name))
            }
            XCTAssertTrue(a.ownsLegacyData(in: prefs))
            XCTAssertFalse(a.canClaimLegacyData(in: prefs))
            store.resetAccount()
            try await store.activate(a)
            XCTAssertEqual(store.hiddenKeys, ["old", "both", "local"])
            b.claimLegacyOwnership(in: prefs)
            XCTAssertFalse(b.ownsLegacyData(in: prefs))
        }
    }

    func testEligibilityAndAccountBoundSnapshots() throws {
        try isolated { prefs, base in
            prefs.set(["unowned"], forKey: "dislikedVideos")
            for scope in [AccountScope.pending, .guest, .unidentified, .member("../other"), a] {
                XCTAssertNil(try Store.Snapshot(scope: scope, defaults: prefs))
            }
            prefs.set(["a"], forKey: a.key("dislikedVideos")!)
            prefs.set(["b"], forKey: b.key("hiddenRecommendations")!)
            let first = try XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs))
            let second = try XCTUnwrap(Store.Snapshot(scope: b, defaults: prefs))
            let urlB = try Store.migrate(second, base: base)
            let urlA = try Store.migrate(first, base: base)
            XCTAssertTrue(urlA != urlB)
            XCTAssertEqual(try query(urlA, "SELECT count(*) FROM preferences WHERE id='a' AND disliked AND hidden"), 1)
            XCTAssertEqual(try query(urlB, "SELECT count(*) FROM preferences WHERE id='b' AND hidden AND NOT disliked"), 1)
            _ = try query(urlA, "UPDATE import_state SET owner='other'")
            XCTAssertThrowsError(try Store.migrate(first, base: base))
        }
    }

    func testRoundTripOverlapUnknownDatesAndOrphans() throws {
        try isolated { prefs, base in
            let metadata: [String: HiddenContentStore.HiddenInfo] = [
                "both": .init(title: "Ö・'🔊", subtitle: "A\u{0}B", thumbnail: nil, date: .distantPast),
                "local": .init(title: "T", subtitle: "", thumbnail: "art", date: Date(timeIntervalSinceReferenceDate: 42.5)),
                "orphan": .init(title: "O", subtitle: "", thumbnail: nil, date: .distantPast)
            ]
            let bytes = try JSONEncoder().encode(metadata)
            prefs.set(["both", "rated"], forKey: a.key("dislikedVideos")!)
            prefs.set(["local", "both"], forKey: a.key("hiddenRecommendations")!)
            prefs.set(bytes, forKey: a.key("hiddenRecommendationInfo")!)
            let snapshot = try XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs))
            let url = try Store.migrate(snapshot, base: base)
            let before = try Data(contentsOf: url)
            try Store.migrate(snapshot, base: base)
            XCTAssertEqual(try Data(contentsOf: url), before)
            XCTAssertEqual(try query(url, "PRAGMA user_version"), 1)
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences"), 4)
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE hidden"), 3)
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE disliked"), 2)
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE id='local' AND list_position=0 AND NOT disliked AND date_reference=42.5"), 1)
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE id='both' AND date_reference IS NULL AND thumbnail IS NULL"), 1)
            XCTAssertEqual(prefs.data(forKey: a.key("hiddenRecommendationInfo")!), bytes)
        }
    }

    func testFailureRollsBackAndRetryPicksUpEdits() throws {
        try isolated { prefs, base in
            let key = a.key("dislikedVideos")!
            let info = a.key("hiddenRecommendationInfo")!
            func migrate() throws -> URL {
                try Store.migrate(XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs)), base: base)
            }
            prefs.set(["old"], forKey: key)
            let url = try migrate()
            prefs.set(["new"], forKey: key)
            prefs.set(Data([0]), forKey: info)
            XCTAssertThrowsError(try migrate())
            prefs.removeObject(forKey: info)
            _ = try query(url, "CREATE TRIGGER stop BEFORE INSERT ON preferences BEGIN SELECT RAISE(ABORT,'stop'); END")
            XCTAssertThrowsError(try migrate())
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE id='old'"), 1)
            _ = try query(url, "DROP TRIGGER stop")
            _ = try migrate()
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE id='new'"), 1)
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE id='old'"), 0)
            _ = try query(url, "PRAGMA user_version=9")
            XCTAssertThrowsError(try migrate())
            XCTAssertEqual(try query(url, "PRAGMA user_version"), 9)
        }
    }

    func testLargeSnapshotWithoutLegacyCaps() throws {
        try isolated { prefs, base in
            let ids = (0..<10_000).map(String.init)
            prefs.set(ids, forKey: a.key("dislikedVideos")!)
            let source = try XCTUnwrap(Store.Snapshot(scope: a, defaults: prefs))
            let url = try Store.migrate(source, base: base)
            XCTAssertEqual(try query(url, "SELECT count(*) FROM preferences WHERE hidden AND disliked"), ids.count)
            XCTAssertEqual(prefs.stringArray(forKey: a.key("dislikedVideos")!), ids)
        }
    }
}
