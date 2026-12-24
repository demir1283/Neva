import Foundation
import Observation

/// What a hidden item is, read from its id: songs and videos have 11-character ids,
/// albums MPRE…, channels UC…, playlists VL… / PL… / RD… / OLAK…. Singles and EPs have an
/// album's id: only their subtitle says so ("Single • Artist").
enum HiddenKind: Int, CaseIterable, Identifiable, Sendable {
    case artist, playlist, album, single, song, other
    var id: Int { rawValue }

    static func of(_ key: String, subtitle: @autoclosure () -> String? = nil) -> HiddenKind {
        if key.hasPrefix("MPRE") { return YTWords.isSingle(subtitle() ?? "") ? .single : .album }
        if key.hasPrefix("UC") { return .artist }
        if ["VL", "PL", "RD", "OLAK"].contains(where: { key.hasPrefix($0) }) { return .playlist }
        if key.count == 11 { return .song }
        return .other
    }
}

extension Set where Element == String {
    /// Whether these hidden keys cover the item: itself, or an artist of it.
    func hides(_ item: MediaItem) -> Bool {
        !isEmpty && (contains(item.recommendationKey) || item.artists.contains { contains($0.id) })
    }
}

/// One independently navigable window per section. While counting matches
/// retain only the requested page (or the last page after a bulk removal).
struct HiddenPage: Sendable {
    static let size = 20
    struct Section: Identifiable, Sendable {
        let kind: HiddenKind
        var id: HiddenKind { kind }
        var count = 0
        var keys: [String] = []
        var index: Int { min(requested, (count - 1) / HiddenPage.size) }
        let requested: Int

        mutating func append(_ key: String) {
            let page = count / HiddenPage.size
            if page <= requested {
                if count % HiddenPage.size == 0 { keys.removeAll(keepingCapacity: true) }
                keys.append(key)
            }
            count += 1
        }
    }

    private(set) var sections: [Section]
    var info: [String: HiddenContentStore.HiddenInfo] = [:]
    var keys: [String] { sections.flatMap(\.keys) }

    init(indices: [HiddenKind: Int]) {
        sections = HiddenKind.allCases.map { Section(kind: $0, requested: max(0, indices[$0] ?? 0)) }
    }

    mutating func consider(_ key: String, query: String, title: @autoclosure () -> String?,
                           subtitle: @autoclosure () -> String?) {
        let subtitle = subtitle()
        guard query.isEmpty || key.localizedCaseInsensitiveContains(query)
            || title()?.localizedCaseInsensitiveContains(query) == true
            || subtitle?.localizedCaseInsensitiveContains(query) == true else { return }
        sections[HiddenKind.of(key, subtitle: subtitle).rawValue].append(key)
    }
}

/// One set per active account. Lists that filter their contents observe the
/// whole set, while a track row only observes membership of its own key.
@MainActor @Observable
private final class HiddenMembership {
    @ObservationIgnored private var keys: Set<String>

    init(_ keys: Set<String> = []) { self.keys = keys }

    var all: Set<String> {
        access(keyPath: \.all)
        return keys
    }

    subscript(key: String) -> Bool {
        access(keyPath: \HiddenMembership[key])
        return keys.contains(key)
    }

    func insert(_ key: String) {
        guard !keys.contains(key) else { return }
        withMutation(keyPath: \.all) {
            withMutation(keyPath: \HiddenMembership[key]) {
                _ = keys.insert(key)
            }
        }
    }

    func remove(_ removed: Set<String>) {
        guard !removed.isEmpty else { return }
        withMutation(keyPath: \.all) {
            for key in removed {
                withMutation(keyPath: \HiddenMembership[key]) {
                    _ = keys.remove(key)
                }
            }
        }
    }
}

@MainActor @Observable
final class HiddenContentStore {
    private let defaults: UserDefaults
    private let base: URL
    @ObservationIgnored private var writer: ContentPreferenceStore.Writer?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var onStorageFailure: (() -> Void)?
    /// Told when `recover` had to step in.
    @ObservationIgnored var onRecovery: ((Recovery) -> Void)?
    enum Recovery { case startedOver, temporary }
    private(set) var disliked: Set<String> = []
    private var scope: AccountScope = .pending
    // Replacing the membership invalidates the previous account's observers
    // without publishing an individual change for every imported key.
    private var membership = HiddenMembership()
    var hiddenKeys: Set<String> { membership.all }
    func isHidden(_ key: String) -> Bool { membership[key] }
    /// The item itself or an artist of it (each row observes only its own keys).
    func hides(_ item: MediaItem) -> Bool {
        membership[item.recommendationKey] || item.artists.contains { !$0.id.isEmpty && membership[$0.id] }
    }
    private(set) var revision = 0
    // Sessions without a persistent account keep their records only until reset.
    @ObservationIgnored private var transient: [String: HiddenInfo] = [:]

    init(defaults: UserDefaults = .standard, base: URL = ContentPreferenceStore.baseDirectory) {
        self.base = base
        self.defaults = defaults
    }

    /// What each hidden item was, for the list in Settings → Privacy (items hidden before
    /// 2.8 have no entry and show as an older record).
    struct HiddenInfo: Codable, Equatable, Sendable {
        let title: String
        let subtitle: String
        let thumbnail: String?
        let date: Date
    }

    func page(query: String = "", indices: [HiddenKind: Int] = [:]) async throws -> HiddenPage {
        let term = query.trimmingCharacters(in: .whitespaces)
        let token = revision
        try Task.checkCancellation()
        if let writer {
            let page = try await writer.page(query: term, indices: indices)
            try Task.checkCancellation()
            guard token == revision else { throw CancellationError() }
            return page
        }
        var page = HiddenPage(indices: indices)
        for key in hiddenKeys.sorted(by: { a, b in
            let da = transient[a]?.date ?? .distantPast, db = transient[b]?.date ?? .distantPast
            return da != db ? da > db : a < b
        }) {
            page.consider(key, query: term, title: transient[key]?.title, subtitle: transient[key]?.subtitle)
        }
        for key in page.keys { page.info[key] = transient[key] }
        return page
    }

    func resetAccount() {
        generation += 1
        scope = .pending
        writer = nil
        disliked = []
        membership = HiddenMembership()
        transient = [:]
        revision += 1
    }

    func activate(_ next: AccountScope) async throws {
        guard scope != next else { return }
        resetAccount()
        let token = generation
        let loaded = try await ContentPreferenceStore.load(next, defaults: defaults, base: base)
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        adopt(loaded, as: next)
    }

    /// `activate` failed: the preferences must not keep the whole app closed. A damaged or
    /// missing database is set aside and a new one begun (from the old defaults, while
    /// they are still there); when that isn't possible either, this session keeps its
    /// preferences in memory only, and the file is left for the next start.
    func recover(_ next: AccountScope, after error: Error) async throws {
        if error is CancellationError { throw error }
        EngineLog.write("İçerik tercihleri açılamadı: \(error)")
        let token = generation
        let failure = error as? ContentPreferenceStore.Failure
        if let failure, failure.canStartOver {
            do {
                if failure.isDamage { try await ContentPreferenceStore.setAside(next, base: base) }
                let loaded = try await ContentPreferenceStore.load(next, defaults: defaults, base: base, startingOver: true)
                try Task.checkCancellation()
                guard generation == token else { throw CancellationError() }
                adopt(loaded, as: next)
                EngineLog.write("İçerik tercihleri: yeni veritabanı, \(hiddenKeys.count) kayıt")
                onRecovery?(.startedOver)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                EngineLog.write("İçerik tercihleri yeniden kurulamadı: \(error)")
            }
        }
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        // What the old defaults still hold counts for this session too.
        let kept = (try? ContentPreferenceStore.Snapshot(scope: next, defaults: defaults)?.rows()) ?? [:]
        scope = next
        writer = nil
        disliked = Set(kept.filter { $0.value.disliked }.keys)
        membership = HiddenMembership(Set(kept.filter { $0.value.hidden }.keys))
        revision += 1
        onRecovery?(.temporary)
    }

    private func adopt(_ loaded: ContentPreferenceStore.Loaded?, as next: AccountScope) {
        loaded?.finishCleanup(in: defaults, scope: next)
        scope = next
        writer = loaded?.writer
        disliked = loaded?.disliked ?? []
        membership = HiddenMembership(loaded?.hidden ?? [])
        revision += 1
    }

    /// The account said an earlier version's records are its own: they join what it has.
    /// The old copy goes only once they are saved.
    func claimLegacy() async throws {
        guard let old = ContentPreferenceStore.Snapshot(unclaimedFor: scope, defaults: defaults) else { return }
        guard let writer else { throw ContentPreferenceStore.Failure.verification }
        let token = generation
        let rows = try old.rows()
        try await writer.merge(rows)
        for key in old.keys { defaults.removeObject(forKey: key) }
        guard generation == token else { throw CancellationError() }
        // What was already known here wins, as in the database.
        let fresh = rows.filter { $0.value.hidden && !membership[$0.key] }
        guard !fresh.isEmpty else { return }
        disliked.formUnion(fresh.filter { $0.value.disliked }.keys)
        membership = HiddenMembership(hiddenKeys.union(fresh.keys))
        revision += 1
    }

    /// An acknowledged rating and its visibility are one row, even when
    /// the song has already advanced and no description is available.
    func setDisliked(_ key: String, _ value: Bool, track: TrackInfo?) {
        if value {
            disliked.insert(key)
            let info = track.map { HiddenInfo(title: $0.title, subtitle: $0.artist,
                                               thumbnail: $0.artwork, date: Date()) }
            hide(key, info: info)
        } else if disliked.remove(key) != nil {
            remove(key)
        }
    }

    func hide(_ key: String, info: HiddenInfo?) {
        membership.insert(key)
        persist(key, details: info)
        revision += 1
    }

    // Only the page that observed a missing description may fill it in.
    // Enrichment does not change order or restart the current lookup task.
    func describe(_ key: String, as info: HiddenInfo, revision expected: Int) {
        guard expected == revision, hiddenKeys.contains(key) else { return }
        persist(key, details: info)
    }

    private func persist(_ key: String, details: HiddenInfo?) {
        if writer == nil, let details { transient[key] = details }
        let rated = disliked.contains(key)
        // A non-null list position represents a local hide. New entries
        // sort by date, not by the legacy array offset.
        let row = ContentPreferenceStore.Row(disliked: rated, listPosition: rated ? nil : 0,
            title: details?.title, subtitle: details?.subtitle, thumbnail: details?.thumbnail,
            date: details.flatMap { $0.date == .distantPast ? nil : $0.date.timeIntervalSinceReferenceDate })
        save([key: row])
    }

    func remove(_ key: String) {
        guard !disliked.contains(key), membership[key] else { return }
        membership.remove([key])
        transient[key] = nil
        revision += 1
        save([key: .init()])
    }

    func retain(_ keys: Set<String>) {
        // A pending undo must survive a rejected or delayed server response.
        let removed = hiddenKeys.subtracting(keys).subtracting(disliked)
        guard !removed.isEmpty else { return }
        membership.remove(removed)
        for key in removed { transient[key] = nil }
        revision += 1
        save(Dictionary(uniqueKeysWithValues: removed.map { ($0, .init()) }))
    }

    private func save(_ changes: [String: ContentPreferenceStore.Row]) {
        let token = generation
        writer?.apply(changes) { [weak self] in
            guard let self, self.generation == token else { return }
            EngineLog.write("İçerik tercihleri: SQLite kaydı başarısız.")
            self.onStorageFailure?()
        }
    }
}
