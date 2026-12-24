import Foundation

/// Stores the last song and decides whether a newer play on another device wins.
/// The controller rebuilds the queue only after checking that playback is still idle.
@MainActor
final class PlaybackSessionStore {
    private let defaults: UserDefaults
    private var sessionKey: String?
    private var lastSave = Date.distantPast

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Capture the last known channel before a new login can change the cache.
        // Unlike older preferences, lastSong could still change after 7.1.
        if defaults.data(forKey: Self.legacyKey) != nil,
           defaults.object(forKey: Self.ownerKey) == nil {
            defaults.set(MusicChannels.savedOwner(in: defaults) ?? "", forKey: Self.ownerKey)
        }
    }

    func activate(_ scope: AccountScope) {
        let next = scope.key(Self.legacyKey)
        guard next != sessionKey else { return }
        sessionKey = next
        lastSave = .distantPast
        guard let next, case let .member(owner) = scope,
              scope.ownsLegacyData(in: defaults),
              defaults.string(forKey: Self.ownerKey) == owner,
              let old = defaults.data(forKey: Self.legacyKey),
              Self.decode(old) != nil else { return }
        if defaults.object(forKey: next) == nil { defaults.set(old, forKey: next) }
        if defaults.data(forKey: next) == old {
            defaults.removeObject(forKey: Self.legacyKey)
            defaults.removeObject(forKey: Self.ownerKey)
        }
    }

    /// The account claimed an earlier version's records (AccountScope): the last song is
    /// one of them, unless it has a newer one of its own.
    func claimLegacy(_ scope: AccountScope) {
        guard case let .member(owner) = scope, scope.ownsLegacyData(in: defaults),
              scope.key(Self.legacyKey) == sessionKey, defaults.data(forKey: Self.legacyKey) != nil,
              (defaults.string(forKey: Self.ownerKey) ?? "").isEmpty else { return }
        defaults.set(owner, forKey: Self.ownerKey)
        sessionKey = nil
        activate(scope)
    }

    /// Only the current song and where it was (a few hundred bytes); the queue is rebuilt.
    private struct SavedSession: Codable {
        var items: [QueueEntry]
        var index: Int
        var position: Double
        var continuation: String?
        /// When it was saved (absent in sessions saved before 3.2.1).
        var savedAt: Date? = nil
    }

    private static let legacyKey = "lastSong"
    private static let ownerKey = "legacyLastSongOwner"

    struct ResumePoint {
        let song: QueueEntry
        let position: Double
        let savedAt: Date?
    }

    enum Selection {
        case local(ResumePoint)
        case history(MediaItem)
    }

    func shouldSave(at now: Date) -> Bool {
        sessionKey != nil && now.timeIntervalSince(lastSave) > 15
    }

    func save(_ song: QueueEntry, position: Double, at now: Date = Date()) {
        guard let sessionKey, song.videoId != nil, position.isFinite, position >= 0 else { return }
        let saved = SavedSession(items: [song], index: 0, position: position, continuation: nil, savedAt: now)
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: sessionKey)
            lastSave = now
        }
    }

    func load() -> ResumePoint? {
        guard let sessionKey, let data = defaults.data(forKey: sessionKey) else { return nil }
        return Self.decode(data)
    }

    private static func decode(_ data: Data) -> ResumePoint? {
        guard let saved = try? JSONDecoder().decode(SavedSession.self, from: data),
              saved.items.indices.contains(saved.index), saved.items[saved.index].videoId != nil,
              saved.position.isFinite, saved.position >= 0 else { return nil }
        return ResumePoint(song: saved.items[saved.index], position: saved.position, savedAt: saved.savedAt)
    }

    /// Keep the local position unless today's history shows a different song
    /// and the local play is known to predate today.
    func select(saved: ResumePoint?, history: BrowsePage?, now: Date = Date()) -> Selection? {
        let section = history?.sections.first { $0.hasTracks }
        let latest = section?.items.first { $0.isTrack }
        let latestToday = YTWords.is(section?.title ?? "", .today)
        guard let saved else { return latest.map(Selection.history) }
        guard let latest, latest.videoId != saved.song.videoId else { return .local(saved) }
        let historyIsNewer = latestToday && (saved.savedAt.map { $0 < Calendar.current.startOfDay(for: now) } ?? false)
        EngineLog.write("Son oturum: bu Mac'te \(saved.song.title), geçmişte \(latest.title)\(latestToday ? " (bugün)" : "")"
                        + " → \(historyIsNewer ? "geçmiş" : "bu Mac")")
        return historyIsNewer ? .history(latest) : .local(saved)
    }
}
