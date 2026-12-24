import Foundation

/// Only a recognized channel can read persistent personal preferences.
/// The account command also returns email as a fallback. It cannot identify a channel.
enum AccountScope: Equatable {
    case pending, guest, unidentified
    case member(String)

    init(loggedIn: Bool, handle: String?) {
        guard loggedIn else { self = .guest; return }
        guard let handle, handle.hasPrefix("@"), handle.count > 1 else {
            self = .unidentified
            return
        }
        self = .member(MusicChannels.owner(of: handle))
    }

    func key(_ name: String) -> String? {
        guard case let .member(owner) = self else { return nil }
        return "account.\(owner).\(name)"
    }

    /// Pin the previous owner before sign-out or another channel can replace
    /// the music-channel cache. Never assign unowned records to a later login.
    private static let legacyOwnerKey = "legacyAccountOwner"
    static func pinLegacyOwner(in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: legacyOwnerKey) == nil else { return }
        defaults.set(MusicChannels.savedOwner(in: defaults) ?? "", forKey: legacyOwnerKey)
    }

    func ownsLegacyData(in defaults: UserDefaults) -> Bool {
        guard case let .member(owner) = self, !owner.isEmpty else { return false }
        return defaults.string(forKey: Self.legacyOwnerKey) == owner
    }

    // MARK: Records nobody is known to own
    //
    // The owner is read from the music-channel cache, which Neva has only since 3.6 (and
    // only once it looked a channel up). Without it the old records can't be matched to a
    // channel: the listener is asked, once per channel, whether they are theirs.

    private static let declinedName = "legacyDeclined"

    /// Old hidden content is here, with no owner known, and this
    /// channel hasn't been asked about it (or put the question off).
    func canClaimLegacyData(in defaults: UserDefaults = .standard) -> Bool {
        guard case .member = self, defaults.string(forKey: Self.legacyOwnerKey) == "",
              let declined = key(Self.declinedName), !defaults.bool(forKey: declined) else { return false }
        return ["dislikedVideos", "hiddenRecommendations"].contains { defaults.stringArray(forKey: $0)?.isEmpty == false }
    }

    /// "Not mine": nothing is deleted, this channel just isn't asked again.
    func declineLegacyData(in defaults: UserDefaults = .standard) {
        guard let key = key(Self.declinedName) else { return }
        defaults.set(true, forKey: key)
    }

    /// "Mine": from now on this channel is the owner. Never replaces a known owner.
    func claimLegacyOwnership(in defaults: UserDefaults = .standard) {
        guard case let .member(owner) = self, defaults.string(forKey: Self.legacyOwnerKey) == "" else { return }
        defaults.set(owner, forKey: Self.legacyOwnerKey)
        migratePreferences(in: defaults)
    }

    /// Interrupted copies are safe to retry. Already edited values always win.
    func migratePreferences(in defaults: UserDefaults = .standard) {
        guard ownsLegacyData(in: defaults) else { return }
        // ContentPreferenceStore handles its own verified, account-bound cleanup.
        for name in ["inboxSeen", "inboxReleaseDates", "inboxFirstListed", "fakeReleaseSources"] {
            guard let destination = key(name), let old = defaults.object(forKey: name) as? NSObject else { continue }
            if defaults.object(forKey: destination) == nil { defaults.set(old, forKey: destination) }
            if old.isEqual(defaults.object(forKey: destination)) {
                defaults.removeObject(forKey: name)
            }
        }
    }
}
