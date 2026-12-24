import CryptoKit
import Foundation

/// Which YouTube channels are music channels (artists, labels, festivals: their videos are
/// in YouTube's Music category), as the bell found out (HomeNotifications.notificationItems).
/// Kept in the app's settings for a week, so a start doesn't look the same 40 channels up
/// again. Only a channel id, yes or no, and when it was checked: no titles, nothing played.
/// At most 300 channels; another account starts empty (the account is kept only as a
/// hash, `owner`), and signing out forgets them.
struct MusicChannels {
    struct Entry: Codable, Equatable {
        var music: Bool
        var at: Date
    }

    private struct Stored: Codable {
        var owner: String
        var entries: [String: Entry]
    }

    static let lifetime: TimeInterval = 7 * 86_400
    static let limit = 300
    static let defaultsKey = "musicChannels"

    /// The account they were checked for (owner(of:)); empty: none known, nothing saved.
    private(set) var owner: String
    private(set) var entries: [String: Entry]

    init(owner: String = "", entries: [String: Entry] = [:]) {
        self.owner = owner
        self.entries = entries
    }

    /// Whether the channel is a music channel; nil: not known, or checked over a week ago.
    subscript(channel: String) -> Bool? {
        get { music(channel, at: Date()) }
        set { set(channel, newValue, at: Date()) }
    }

    func music(_ channel: String, at now: Date) -> Bool? {
        guard let e = entries[channel], now.timeIntervalSince(e.at) < Self.lifetime else { return nil }
        return e.music
    }

    mutating func set(_ channel: String, _ music: Bool?, at now: Date) {
        entries[channel] = music.map { Entry(music: $0, at: now) }
    }

    /// Without what is a week old, and only the 300 checked last.
    func pruned(at now: Date) -> MusicChannels {
        var fresh = entries.filter { now.timeIntervalSince($0.value.at) < Self.lifetime }
        if fresh.count > Self.limit {
            let newest = fresh.sorted { ($0.value.at, $0.key) > ($1.value.at, $1.key) }.prefix(Self.limit)
            fresh = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        return MusicChannels(owner: owner, entries: fresh)
    }

    // MARK: Kept in the settings

    /// The account as a hash of its handle ("" when not known).
    static func owner(of handle: String?) -> String {
        guard let handle, !handle.isEmpty else { return "" }
        return SHA256.hash(data: Data(handle.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func savedOwner(in defaults: UserDefaults) -> String? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return (try? JSONDecoder().decode(Stored.self, from: data))?.owner
    }

    /// Only a recognized channel may reuse classifications across sessions.
    static func load(for scope: AccountScope, from defaults: UserDefaults = .standard, at now: Date = Date()) -> MusicChannels {
        guard case let .member(owner) = scope else { return MusicChannels() }
        guard !owner.isEmpty, let data = defaults.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.owner == owner else {
            return MusicChannels(owner: owner)
        }
        return MusicChannels(owner: owner, entries: stored.entries).pruned(at: now)
    }

    /// Keeps what is known (pruned). Nothing is written without a known account.
    func save(to defaults: UserDefaults = .standard, at now: Date = Date()) {
        guard !owner.isEmpty,
              let data = try? JSONEncoder().encode(Stored(owner: owner, entries: pruned(at: now).entries)) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// Signing out: nothing is kept.
    static func forget(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}
