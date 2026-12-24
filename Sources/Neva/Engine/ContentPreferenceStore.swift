import Foundation
import SQLite3

/// Version 1 mirrors the old defaults. Version 2 is authoritative: a stale
/// snapshot must never resurrect a preference removed by the user.
enum ContentPreferenceStore {
    enum Failure: Error {
        case invalidSource, wrongDatabase, verification, sqlite(Int32)
        /// Written by a later Neva: left alone.
        case newerDatabase

        /// The file itself can't be used (damaged, or not this account's), as opposed to
        /// one that can't be reached right now (disk full, busy, no permission).
        var isDamage: Bool {
            switch self {
            case .wrongDatabase, .verification: return true
            case let .sqlite(code): return [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xff)
            case .invalidSource, .newerDatabase: return false
            }
        }

        /// A new database can take over: the file is damaged, or the old defaults it
        /// would be filled from can't be read.
        var canStartOver: Bool {
            if case .invalidSource = self { return true }
            return isDamage
        }
    }

    struct Snapshot: Sendable, Equatable {
        let owner: String
        let dislikes: [String]
        let listed: [String]
        let metadata: Data?

        // Capture the exact source keys. A global value can only belong to
        // the pinned owner; a conflicting shadow copy must not be discarded.
        private(set) var keys: [String] = []
        private(set) var conflict = false
        init?(scope: AccountScope, defaults: UserDefaults = .standard) throws {
            guard case let .member(owner) = scope, owner.utf8.count == 64,
                  owner.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let ratingKey = scope.key("dislikedVideos"),
                  let listKey = scope.key("hiddenRecommendations"),
                  let infoKey = scope.key("hiddenRecommendationInfo") else { return nil }
            let legacy = scope.ownsLegacyData(in: defaults)
            var sources: [String] = []
            var conflicting = false
            func value(_ key: String, _ original: String) -> Any? {
                let scoped = defaults.object(forKey: key)
                let global = legacy ? defaults.object(forKey: original) : nil
                if scoped != nil { sources.append(key) }
                if global != nil { sources.append(original) }
                if let scoped, let global, (scoped as? NSObject)?.isEqual(global) != true {
                    conflicting = true
                }
                return scoped ?? global
            }
            let ratings = value(ratingKey, "dislikedVideos")
            let keys = value(listKey, "hiddenRecommendations")
            let info = value(infoKey, "hiddenRecommendationInfo")
            guard ratings != nil || keys != nil || info != nil else { return nil }
            guard let dislikes = (ratings ?? [String]()) as? [String],
                  let listed = (keys ?? [String]()) as? [String],
                  info == nil || info is Data else { throw Failure.invalidSource }
            self.owner = owner
            self.dislikes = dislikes
            self.listed = listed
            self.metadata = info as? Data
            self.keys = sources
            self.conflict = conflicting
        }

        /// What an earlier Neva kept without saying whose it was, for the account that
        /// claims it. A damaged description list is left out; the ids count.
        init?(unclaimedFor scope: AccountScope, defaults: UserDefaults) {
            guard case let .member(owner) = scope else { return nil }
            let names = ["dislikedVideos", "hiddenRecommendations", "hiddenRecommendationInfo"]
            keys = names.filter { defaults.object(forKey: $0) != nil }
            guard !keys.isEmpty else { return nil }
            self.owner = owner
            dislikes = (defaults.stringArray(forKey: names[0]) ?? []).filter { !$0.isEmpty }
            listed = (defaults.stringArray(forKey: names[1]) ?? []).filter { !$0.isEmpty }
            metadata = defaults.data(forKey: names[2]).flatMap { (data: Data) -> Data? in
                let info = try? JSONDecoder().decode([String: HiddenContentStore.HiddenInfo].self, from: data)
                return info.map { $0[""] == nil } == true ? data : nil
            }
        }

        func rows() throws -> [String: Row] {
            var result: [String: Row] = [:]
            // Set iteration in older releases was unordered. Preserve membership,
            // never infer rating dates from the position in dislikedVideos.
            for id in dislikes { result[id, default: Row()].disliked = true }
            for (position, id) in listed.enumerated() {
                result[id, default: Row()].listPosition = position
            }
            if let metadata {
                let info = try JSONDecoder().decode([String: HiddenContentStore.HiddenInfo].self, from: metadata)
                for (id, value) in info {
                    // Preserve orphan metadata without making it an active preference.
                    result[id, default: Row()].title = value.title
                    result[id]?.subtitle = value.subtitle
                    result[id]?.thumbnail = value.thumbnail
                    if value.date != .distantPast {
                        result[id]?.date = value.date.timeIntervalSinceReferenceDate
                    }
                }
            }
            guard result[""] == nil else { throw Failure.invalidSource }
            return result
        }
    }

    struct Row: Equatable, Sendable {
        var disliked = false
        var listPosition: Int?
        var title: String?
        var subtitle: String?
        var thumbnail: String?
        var date: Double?
        var hidden: Bool { disliked || listPosition != nil }
    }

    // A quick return to an account must wait for its outstanding writes.
    private static let io = DispatchQueue(label: "neva.preferences", qos: .utility)

    static func flush() { io.sync {} }

    struct Loaded: Sendable {
        let writer: Writer
        var disliked = Set<String>()
        var hidden = Set<String>()
        fileprivate var cleanup: Cleanup?

        // Called only after COMMIT and the caller's account-generation check.
        @MainActor func finishCleanup(in defaults: UserDefaults, scope: AccountScope) {
            guard let cleanup, scope == .member(cleanup.owner),
                  let marker = scope.key("contentPreferencesCleanupV2") else { return }
            do {
                let current = try Snapshot(scope: scope, defaults: defaults)
                guard current == cleanup.snapshot else { return }
                let keys = current?.keys ?? []
                for key in keys { defaults.removeObject(forKey: key) }
                guard keys.allSatisfy({ defaults.object(forKey: $0) == nil }) else { return }
                defaults.set(true, forKey: marker)
            } catch {
                // A concurrent edit or an invalid source must leave defaults intact.
                return
            }
        }
    }

    /// The connection is only accessed on io. Each enqueued operation retains
    /// its own account's writer until completion, including after sign-out.
    final class Writer: @unchecked Sendable {
        private let db: Database
        fileprivate init(_ db: Database) { self.db = db }

        func page(query: String, indices: [HiddenKind: Int]) async throws -> HiddenPage {
            try await withCheckedThrowingContinuation { continuation in
                io.async { [self] in
                    continuation.resume(with: Result { try db.page(query: query, indices: indices) })
                }
            }
        }

        /// Adds an earlier version's records; what the account has already wins.
        func merge(_ rows: [String: Row]) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                io.async { [self] in
                    continuation.resume(with: Result {
                        try db.execute("BEGIN IMMEDIATE")
                        do {
                            let present = try db.read()
                            try db.insert(rows.filter { present[$0.key] == nil })
                            try db.execute("COMMIT")
                        } catch {
                            try? db.execute("ROLLBACK")
                            throw error
                        }
                    })
                }
            }
        }

        func apply(_ changes: [String: Row], failed: @escaping @MainActor @Sendable () -> Void) {
            guard !changes.isEmpty else { return }
            io.async { [self] in
                do {
                    try db.execute("BEGIN IMMEDIATE")
                    do {
                        try db.insert(changes, live: true)
                        try db.execute("COMMIT")
                    } catch {
                        try? db.execute("ROLLBACK")
                        throw error
                    }
                } catch {
                    DispatchQueue.main.async { failed() }
                }
            }
        }
    }

    fileprivate struct Cleanup: Sendable {
        let owner: String
        let snapshot: Snapshot?
    }

    // UserDefaults supports concurrent reads. Only the main actor removes
    // values, after rechecking the immutable snapshot against this same suite.
    private struct LegacyReader: @unchecked Sendable {
        let defaults: UserDefaults
        let scope: AccountScope
        func snapshot() throws -> Snapshot? {
            try Snapshot(scope: scope, defaults: defaults)
        }
    }

    /// `startingOver`: only after `setAside` (HiddenContentStore.recover). A database that
    /// is gone after its cleanup begins empty, and an unreadable old list is passed over
    /// (it stays in the defaults), instead of refusing to open.
    @MainActor static func load(_ scope: AccountScope, defaults: UserDefaults, base: URL,
                                startingOver: Bool = false) async throws -> Loaded? {
        guard case let .member(owner) = scope, owner.utf8.count == 64,
              owner.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let marker = scope.key("contentPreferencesCleanupV2") else { return nil }
        let completed = defaults.bool(forKey: marker)
        let reader = LegacyReader(defaults: defaults, scope: scope)
        return try await withCheckedThrowingContinuation { continuation in
            io.async {
                continuation.resume(with: Result {
                    let (_, db) = try open(owner: owner, base: base)
                    try db.execute("BEGIN IMMEDIATE")
                    do {
                        let version = try db.scalar("PRAGMA user_version").flatMap { Int($0) } ?? 0
                        guard version <= 2 else { throw Failure.newerDatabase }
                        let importing = version != 2
                        var snapshot: Snapshot?
                        if importing {
                            // Never replay defaults into a missing or downgraded
                            // database after this account completed cleanup.
                            guard !completed || startingOver else { throw Failure.wrongDatabase }
                            try db.prepareSchema(owner: owner)
                            if !completed {
                                do { snapshot = try reader.snapshot(); _ = try snapshot?.rows() }
                                catch where startingOver { snapshot = nil }
                            }
                            if let snapshot { try db.replaceImport(with: snapshot.rows()) }
                            try db.execute("UPDATE import_state SET source='sqlite'; PRAGMA user_version=2")
                        }
                        guard try db.scalar("SELECT owner FROM import_state WHERE source='sqlite'") == owner,
                              try db.scalar("SELECT count(*) FROM import_state") == "1" else {
                            throw Failure.wrongDatabase
                        }
                        var loaded = try db.loadActive()
                        if !completed {
                            // Invalid legacy data must never block a valid v2 store.
                            loaded.cleanup = try? db.verifyCleanup(owner: owner,
                                snapshot: importing ? snapshot : reader.snapshot())
                        }
                        try db.execute("COMMIT")
                        return loaded
                    } catch {
                        try? db.execute("ROLLBACK")
                        throw error
                    }
                })
            }
        }
    }

    private static func file(owner: String, base: URL) -> URL {
        base.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(owner, isDirectory: true)
            .appendingPathComponent("content-preferences.sqlite")
    }

    /// Moves a database that can't be used out of the way, under a name of its own, with
    /// SQLite's side files. Nothing is deleted; an empty file has nothing worth keeping
    /// and stays to be filled.
    @MainActor static func setAside(_ scope: AccountScope, base: URL, now: Date = Date()) async throws {
        guard case let .member(owner) = scope else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            io.async {
                continuation.resume(with: Result {
                    let fm = FileManager.default
                    let path = file(owner: owner, base: base).path
                    let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
                    guard size > 0 else { return }
                    let kept = path + ".damaged-\(Int(now.timeIntervalSince1970))"
                    try fm.moveItem(atPath: path, toPath: kept)
                    for side in ["-journal", "-wal", "-shm"] where fm.fileExists(atPath: path + side) {
                        try fm.moveItem(atPath: path + side, toPath: kept + side)
                    }
                })
            }
        }
    }

    static var baseDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppIdentity.bundleID, isDirectory: true)
    }

    /// The caller supplies an immutable, account-bound snapshot. Never consult
    /// the active session here: it may already belong to a different account.
    @discardableResult
    static func migrate(_ snapshot: Snapshot, base: URL = baseDirectory) throws -> URL {
        let rows = try snapshot.rows()
        let (url, db) = try open(owner: snapshot.owner, base: base)
        try db.execute("BEGIN IMMEDIATE")
        do {
            try db.prepareSchema(owner: snapshot.owner)
            try db.replaceImport(with: rows)
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
        let reopened = try Database(url, readOnly: true)
        guard try reopened.read() == rows else { throw Failure.verification }
        return url
    }

    private static func open(owner: String, base: URL) throws -> (URL, Database) {
        let url = file(owner: owner, base: base)
        let folder = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let db = try Database(url)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return (url, db)
    }

    fileprivate final class Database {
        let handle: OpaquePointer

        init(_ url: URL, readOnly: Bool = false) throws {
            var db: OpaquePointer?
            let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
            let code = sqlite3_open_v2(url.path, &db, flags | SQLITE_OPEN_NOFOLLOW, nil)
            guard code == SQLITE_OK, let db else {
                sqlite3_close(db)
                throw Failure.sqlite(code)
            }
            handle = db
            sqlite3_busy_timeout(db, 1500)
        }

        deinit { sqlite3_close(handle) }

        func execute(_ sql: String) throws {
            let code = sqlite3_exec(handle, sql, nil, nil, nil)
            guard code == SQLITE_OK else { throw Failure.sqlite(code) }
        }

        private func statement(_ sql: String) throws -> OpaquePointer {
            var stmt: OpaquePointer?
            let code = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
            guard code == SQLITE_OK, let stmt else { throw Failure.sqlite(code) }
            return stmt
        }

        func scalar(_ sql: String) throws -> String? {
            let stmt = try statement(sql)
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw Failure.wrongDatabase }
            return text(stmt, 0)
        }

        func prepareSchema(owner: String) throws {
            switch try scalar("PRAGMA user_version") {
            case "0":
                guard try scalar("SELECT count(*) FROM sqlite_master") == "0" else {
                    throw Failure.wrongDatabase
                }
                try execute("""
                    CREATE TABLE import_state (owner TEXT PRIMARY KEY, source TEXT NOT NULL);
                    CREATE TABLE preferences (
                        id TEXT PRIMARY KEY NOT NULL,
                        disliked INTEGER NOT NULL CHECK(disliked IN (0,1)),
                        list_position INTEGER,
                        title TEXT, subtitle TEXT, thumbnail TEXT, date_reference REAL,
                        hidden INTEGER GENERATED ALWAYS AS (disliked OR list_position IS NOT NULL) VIRTUAL
                    ) WITHOUT ROWID;
                    CREATE INDEX preference_dates ON preferences(date_reference DESC, id);
                    PRAGMA user_version = 1;
                    """)
                let stmt = try statement("INSERT INTO import_state VALUES (?, 'defaults')")
                defer { sqlite3_finalize(stmt) }
                try bind(owner, to: stmt, at: 1)
                try finish(stmt)
            case "1":
                guard try scalar("SELECT owner FROM import_state WHERE source = 'defaults'") == owner,
                      try scalar("SELECT count(*) FROM import_state") == "1" else {
                    throw Failure.wrongDatabase
                }
            default:
                throw Failure.wrongDatabase
            }
        }

        private func text(_ stmt: OpaquePointer, _ column: Int32) -> String? {
            guard let bytes = sqlite3_column_text(stmt, column) else { return nil }
            let count = Int(sqlite3_column_bytes(stmt, column))
            return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
        }

        private func bind(_ value: String?, to stmt: OpaquePointer, at index: Int32) throws {
            guard let value else { return } // cleared bindings are NULL
            let code = value.withCString {
                sqlite3_bind_text(stmt, index, $0, Int32(value.utf8.count),
                                  unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard code == SQLITE_OK else { throw Failure.sqlite(code) }
        }

        private func finish(_ stmt: OpaquePointer) throws {
            let code = sqlite3_step(stmt)
            guard code == SQLITE_DONE else { throw Failure.sqlite(code) }
        }

        func replaceImport(with rows: [String: Row]) throws {
            guard try read() != rows else { return }
            try execute("DELETE FROM preferences")
            try insert(rows)
            guard try read() == rows else { throw Failure.verification }
        }

        func insert(_ rows: [String: Row], live: Bool = false) throws {
            let stmt = try statement("""
                INSERT INTO preferences (id, disliked, list_position, title, subtitle, thumbnail, date_reference)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    disliked=excluded.disliked, list_position=excluded.list_position,
                    title=COALESCE(excluded.title, title),
                    subtitle=COALESCE(excluded.subtitle, subtitle),
                    thumbnail=CASE WHEN excluded.title IS NULL THEN thumbnail ELSE excluded.thumbnail END,
                    date_reference=CASE WHEN excluded.title IS NULL THEN date_reference ELSE excluded.date_reference END
                """)
            defer { sqlite3_finalize(stmt) }
            var deletion: OpaquePointer?
            defer { sqlite3_finalize(deletion) }
            for (id, row) in rows {
                guard !id.isEmpty else { throw Failure.invalidSource }
                if live && !row.hidden {
                    if deletion == nil { deletion = try statement("DELETE FROM preferences WHERE id=?") }
                    if let deletion {
                        sqlite3_reset(deletion)
                        try bind(id, to: deletion, at: 1)
                        try finish(deletion)
                    }
                    continue
                }
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                try bind(id, to: stmt, at: 1)
                sqlite3_bind_int(stmt, 2, row.disliked ? 1 : 0)
                if let position = row.listPosition { sqlite3_bind_int64(stmt, 3, Int64(position)) }
                try bind(row.title, to: stmt, at: 4)
                try bind(row.subtitle, to: stmt, at: 5)
                try bind(row.thumbnail, to: stmt, at: 6)
                if let date = row.date { sqlite3_bind_double(stmt, 7, date) }
                try finish(stmt)
            }
        }

        func verifyCleanup(owner: String, snapshot: Snapshot?) throws -> Cleanup? {
            guard try scalar("PRAGMA user_version") == "2",
                  try scalar("PRAGMA integrity_check") == "ok",
                  try scalar("SELECT count(*) FROM pragma_foreign_key_check") == "0" else { return nil }
            if let snapshot {
                guard snapshot.owner == owner, !snapshot.conflict,
                      try read() == snapshot.rows() else { return nil }
            }
            return Cleanup(owner: owner, snapshot: snapshot)
        }

        func loadActive() throws -> Loaded {
            var loaded = Loaded(writer: Writer(self))
            let stmt = try statement("SELECT id, disliked FROM preferences WHERE hidden=1")
            defer { sqlite3_finalize(stmt) }
            while true {
                let code = sqlite3_step(stmt)
                if code == SQLITE_DONE { return loaded }
                guard code == SQLITE_ROW else { throw Failure.sqlite(code) }
                guard let id = text(stmt, 0) else { throw Failure.verification }
                if sqlite3_column_int(stmt, 1) != 0 { loaded.disliked.insert(id) }
                loaded.hidden.insert(id)
            }
        }

        func page(query: String, indices: [HiddenKind: Int]) throws -> HiddenPage {
            // Stream the date index once for exact counts. Keep Foundation's
            // localized matching (SQLite LIKE folds only ASCII by default).
            let scan = try statement("SELECT id, title, subtitle FROM preferences WHERE hidden=1 ORDER BY date_reference DESC, id")
            defer { sqlite3_finalize(scan) }
            var page = HiddenPage(indices: indices)
            while true {
                let code = sqlite3_step(scan)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw Failure.sqlite(code) }
                guard let id = text(scan, 0) else { throw Failure.verification }
                page.consider(id, query: query, title: text(scan, 1), subtitle: text(scan, 2))
            }

            let stmt = try statement("SELECT title, subtitle, thumbnail, date_reference FROM preferences WHERE id=?")
            defer { sqlite3_finalize(stmt) }
            for key in page.keys {
                sqlite3_reset(stmt)
                try bind(key, to: stmt, at: 1)
                let code = sqlite3_step(stmt)
                guard code == SQLITE_ROW else { throw Failure.sqlite(code) }
                if let title = text(stmt, 0), let subtitle = text(stmt, 1) {
                    let date = sqlite3_column_type(stmt, 3) == SQLITE_NULL
                        ? Date.distantPast : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 3))
                    page.info[key] = .init(title: title, subtitle: subtitle, thumbnail: text(stmt, 2), date: date)
                }
            }
            return page
        }

        func read() throws -> [String: Row] {
            var rows: [String: Row] = [:]
            try scan { rows[$0] = $1 }
            return rows
        }

        private func scan(_ consume: (String, Row) -> Void) throws {
            let stmt = try statement("""
                SELECT id, disliked, list_position, title, subtitle, thumbnail, date_reference, hidden
                FROM preferences
                """)
            defer { sqlite3_finalize(stmt) }
            while true {
                let code = sqlite3_step(stmt)
                if code == SQLITE_DONE { return }
                guard code == SQLITE_ROW else { throw Failure.sqlite(code) }
                guard let id = text(stmt, 0) else { throw Failure.verification }
                let row = Row(disliked: sqlite3_column_int(stmt, 1) != 0,
                              listPosition: sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 2)),
                              title: text(stmt, 3), subtitle: text(stmt, 4), thumbnail: text(stmt, 5),
                              date: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6))
                guard row.hidden == (sqlite3_column_int(stmt, 7) != 0) else { throw Failure.verification }
                consume(id, row)
            }
        }
    }
}
