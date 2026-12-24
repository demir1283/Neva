import Foundation

/// A snapshot of one channel’s notification preferences. A refresh retains
/// the same destination even if a different channel opens during a lookup.
@MainActor
final class InboxPreferences {
    let scope: AccountScope
    private let defaults: UserDefaults
    private var recent: [String]
    private(set) var seen: Set<String>

    init(_ scope: AccountScope, defaults: UserDefaults = .standard) {
        self.scope = scope
        self.defaults = defaults
        let ids = scope.key("inboxSeen").flatMap { defaults.stringArray(forKey: $0) } ?? []
        recent = Array(ids.prefix(400))
        seen = Set(recent)
    }

    func markSeen(_ ids: [String]) {
        var unique = Set<String>()
        var kept: [String] = []
        for id in ids + recent where unique.insert(id).inserted {
            kept.append(id)
            if kept.count == 400 { break }
        }
        recent = kept
        seen = unique
        if let key = scope.key("inboxSeen") { defaults.set(recent, forKey: key) }
    }

    func dates(_ name: String) -> [String: Double] {
        guard let key = scope.key(name) else { return [:] }
        return defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    func saveDates(_ dates: [String: Double], for name: String) {
        guard let key = scope.key(name) else { return }
        let newest = dates.sorted { $0.value > $1.value }.prefix(300)
        defaults.set(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }), forKey: key)
    }
}
