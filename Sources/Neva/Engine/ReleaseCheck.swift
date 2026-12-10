import Foundation
import Observation

/// Releases put under an artist's name by someone else. A distributor can deliver a song to
/// YouTube under any artist's name, and YouTube Music then files it under that artist (their
/// page, their "new release"). Each song says who delivered it ("Provided to YouTube by …").
///
/// Only the listener decides: "Sahte / Bu Sanatçıya Ait Değil" on a release or song marks
/// its distributor as not the artist's. From then on everything from that distributor under
/// that artist's name is left out of the bell and "Senin için bildirimler", and tagged
/// "Sahte" on the artist's page; "Sahte İşaretini Kaldır" undoes it. Nothing is guessed:
/// a distributor is looked up only for artists with such a mark. The marks are kept on
/// this Mac; what was looked up is kept in memory only.
@MainActor
@Observable
final class ReleaseCheck {
    static let shared = ReleaseCheck()

    /// Releases and songs found to come from a marked distributor (by recommendationKey).
    private(set) var fakes: Set<String> = []

    /// The artist a release was looked at for (an artist page's own releases name no artist).
    @ObservationIgnored private var artistOf: [String: String] = [:]
    /// Releases and songs looked at and found not marked.
    @ObservationIgnored private var clear: Set<String> = []
    /// videoId → distributor ("" when its description names none).
    @ObservationIgnored private var distributorOf: [String: String] = [:]
    /// "artistId|distributor", lower-cased distributor.
    @ObservationIgnored private var flagged: Set<String>
    private static let flaggedKey = "fakeReleaseSources"

    private init() {
        flagged = Set(UserDefaults.standard.stringArray(forKey: Self.flaggedKey) ?? [])
        // An earlier version's "trusted" list is no longer used.
        UserDefaults.standard.removeObject(forKey: "trustedReleaseSources")
    }

    private static func source(_ artistId: String, _ distributor: String) -> String {
        artistId + "|" + distributor.lowercased()
    }

    /// Whether any distributor is marked for this artist (otherwise nothing is looked up).
    private func hasMarks(_ artistId: String) -> Bool {
        flagged.contains { $0.hasPrefix(artistId + "|") }
    }

    /// The tag on a card: "Sahte", or nil.
    func tag(for item: MediaItem) -> String? {
        fakes.contains(item.recommendationKey) ? M.t("Sahte", "Fake") : nil
    }

    func isFake(_ item: MediaItem) -> Bool { fakes.contains(item.recommendationKey) }

    /// The artist a release or song is checked for: its first artist, or the artist whose
    /// page listed it.
    func artistId(for item: MediaItem) -> String? {
        if let id = item.artists.first?.id, id.hasPrefix("UC") { return id }
        return artistOf[item.recommendationKey]
    }

    /// The items not from a marked distributor. Only releases (singles, EPs, albums) of
    /// artists with a mark are looked at; everything else stays as it is.
    func keepOwn(_ items: [MediaItem]) async -> [MediaItem] {
        let looked = items.filter { $0.kind == .album && (artistId(for: $0).map(hasMarks) ?? false) }
        let started = Date()
        if !looked.isEmpty {
            EngineLog.write("Sahte çıkış denetimi: \(min(looked.count, 20)) çıkış bakılıyor")
        }
        await judge(Array(looked.prefix(20)), artistId: nil)
        // Diagnostics: the bell (and the home page) wait for this.
        let took = Date().timeIntervalSince(started)
        if took > 3 {
            EngineLog.write("Sahte çıkış denetimi: \(min(looked.count, 20)) çıkış, \(String(format: "%.1f", took)) sn sürdü")
        }
        let out = items.filter { !fakes.contains($0.recommendationKey) }
        if out.count < items.count {
            EngineLog.write("Sahte işaretli dağıtıcılardan çıkışlar bildirimlerden çıkarıldı: \(items.count - out.count)")
        }
        return out
    }

    /// An artist page's releases (twenty at most), when the artist has a mark, for the tags.
    func check(artistPage items: [MediaItem], artistId: String) async {
        guard hasMarks(artistId) else { return }
        await judge(Array(items.filter { $0.kind == .album }.prefix(20)), artistId: artistId)
    }

    /// Four releases looked up at a time (each is an album page and a distributor lookup),
    /// so a check of twenty doesn't take every place at YouTube at once.
    @ObservationIgnored private let gate = AsyncSemaphore(4)

    private func judge(_ items: [MediaItem], artistId: String?) async {
        await withTaskGroup(of: Void.self) { group in
            for item in items {
                group.addTask { @MainActor in
                    await self.gate.wait()
                    defer { self.gate.signal() }
                    await self.judge(item, artistId: artistId)
                }
            }
        }
    }

    private func judge(_ item: MediaItem, artistId: String?) async {
        let key = item.recommendationKey
        if let artistId { artistOf[key] = artistId }
        guard !fakes.contains(key), !clear.contains(key) else { return }
        guard let found = await source(of: item) else { return }
        // Kept for every item, so a mark made or taken off later looks at it again.
        artistOf[key] = found.artist
        if flagged.contains(Self.source(found.artist, found.distributor)) {
            fakes.insert(key)
        } else {
            clear.insert(key)
        }
    }

    /// "Sahte / Bu Sanatçıya Ait Değil": the item's distributor is not the artist's.
    func markFake(_ item: MediaItem) async {
        guard let found = await source(of: item) else { return }
        flagged.insert(Self.source(found.artist, found.distributor))
        save()
        clear = clear.filter { artistOf[$0] != found.artist }
        fakes.insert(item.recommendationKey)
        EngineLog.write("Sahte olarak işaretlendi: \(item.title) — \(found.distributor)")
    }

    /// "Sahte İşaretini Kaldır": the item's distributor is the artist's after all.
    func unmark(_ item: MediaItem) async {
        guard let found = await source(of: item) else { return }
        let source = Self.source(found.artist, found.distributor)
        flagged.remove(source)
        save()
        // Everything that was fake for this mark is looked at again.
        fakes = fakes.filter { artistOf[$0] != found.artist }
        fakes.remove(item.recommendationKey)
    }

    private func save() {
        UserDefaults.standard.set(Array(flagged), forKey: Self.flaggedKey)
    }

    /// The artist and who delivered the item: a song's own, a release's first song's.
    private func source(of item: MediaItem) async -> (artist: String, distributor: String)? {
        guard let artist = artistId(for: item) else { return nil }
        var videoId = item.videoId
        if videoId == nil, item.kind == .album, let id = item.browseId {
            let page = try? await YTMusic.shared.page(for: BrowseTarget(browseId: id, params: nil, kind: .album, title: item.title))
            videoId = page?.sections.flatMap(\.items).first(where: \.isTrack)?.videoId
        }
        guard let v = videoId, let distributor = await distributors([v])[v] else { return nil }
        return (artist, distributor)
    }

    private func distributors(_ ids: [String]) async -> [String: String] {
        let missing = Array(Set(ids.filter { distributorOf[$0] == nil }))
        if !missing.isEmpty {
            let found = (try? await YTMusic.shared.call("distributors", ["videoIds": missing], as: [String: String?].self)) ?? [:]
            for (v, d) in found { distributorOf[v] = d ?? "" }
        }
        var out: [String: String] = [:]
        for v in ids {
            if let d = distributorOf[v], !d.isEmpty { out[v] = d }
        }
        return out
    }
}
