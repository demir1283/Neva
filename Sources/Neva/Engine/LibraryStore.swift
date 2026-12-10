import Foundation
import Observation

/// What the store needs from the engine: whether an account is signed in, the data
/// script's commands (after start-up, errors logged), subscribing, and two things that
/// stay with the engine (Liked Music's index belongs to the ratings; the script's memory).
@MainActor
protocol LibrarySource: CommandSource {
    var loggedIn: Bool { get }
    func setSubscribed(_ on: Bool, channelId: String, params: String?) async throws
    /// Reads Liked Music's songs again (for the player's like button).
    func refreshLikedIndex() async
    /// Lets the data script free the pages it has read.
    func releaseScriptMemory()
}

/// The account's library (playlists, albums, followed artists, podcasts: paged, sortable)
/// and the index of which library playlist holds which song.
///
/// Observed on its own: YTMusic keeps one and forwards `library`, `libraryLoading`,
/// `libraryPaging`, `librarySorts` and `playlistIndex` to it, so a view reading
/// `engine.library` follows this store's changes.
@MainActor @Observable
final class LibraryStore {
    private(set) var library = LibraryData.empty
    private(set) var loading = false
    /// Lists whose later pages are still coming in.
    private(set) var paging: Set<LibraryFilter> = []
    /// The order each list is shown in (saved per list).
    private(set) var sorts: [LibraryFilter: LibrarySort] =
        Dictionary(uniqueKeysWithValues: LibraryFilter.allCases.map { ($0, LibrarySort.saved($0)) })
    /// Library playlist id (without "VL") → its songs.
    private(set) var playlistIndex: [String: IndexedPlaylist] = [:]

    @ObservationIgnored weak var source: (any LibrarySource)?
    /// Albums and playlists just added from the app. YouTube lists them a little later, so
    /// for a while a reload that lacks them keeps them at the top.
    @ObservationIgnored private var justAdded: [String: (list: LibraryFilter, item: MediaItem, at: Date)] = [:]
    /// Lists read to the end, in their current order.
    @ObservationIgnored private var complete: Set<LibraryFilter> = []
    @ObservationIgnored private var runs: [LibraryFilter: UUID] = [:]
    @ObservationIgnored private var pageTasks: [LibraryFilter: Task<Void, Never>] = [:]
    @ObservationIgnored private var indexing = false
    @ObservationIgnored private var indexAgain = false

    private var loggedIn: Bool { source?.loggedIn ?? false }

    private func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
        guard let source else { throw EngineError.notReady }
        return try await source.call(name, args, as: type)
    }

    /// Signed out: nothing is kept.
    func clear() {
        library = .empty
    }

    // MARK: Lists

    /// Every library list: waits for the first pages; the rest come in behind them,
    /// `pagingAfter` seconds later (at start-up the home page has the connection first).
    func loadAll(pagingAfter delay: TimeInterval = 0) async {
        guard loggedIn else { return }
        loading = true
        defer { loading = false }
        await withTaskGroup(of: Void.self) { group in
            for list in LibraryFilter.allCases {
                group.addTask { await self.load(list, pagingAfter: delay) }
            }
        }
    }

    /// Waits until every library list has been read to the end (or given up on).
    func pagesDone() async {
        for task in pageTasks.values { await task.value }
    }

    /// Shows `list` in `sort`. A–Z and Z–A of a list read to the end need no new request.
    func sort(_ list: LibraryFilter, _ sort: LibrarySort) {
        guard sorts[list] != sort else { return }
        sorts[list] = sort
        sort.save(for: list)
        if sort != .recent, complete.contains(list) {
            library[list] = sort.apply(library[list])
            return
        }
        Task { await load(list) }
    }

    /// The first page of `list` in its order, then the rest page by page in the background
    /// (starting `pagingAfter` seconds later). A newer load of the same list makes an older
    /// one stop.
    func load(_ list: LibraryFilter, pagingAfter delay: TimeInterval = 0) async {
        let run = UUID()
        runs[list] = run
        pageTasks[list]?.cancel()
        complete.remove(list)
        paging.remove(list)
        let sort = sorts[list] ?? .recent
        guard let first = try? await call("libraryPage", ["browseId": list.browseId, "params": sort.params],
                                          as: LibraryPage.self),
              runs[list] == run else { return }
        var seen = Set<String>()
        var items = first.items.filter { list.keeps($0) && seen.insert($0.browseId ?? $0.uid).inserted }
        // Just added here but not listed by YouTube yet: kept at the top for two minutes.
        justAdded = justAdded.filter { Date().timeIntervalSince($0.value.at) < 120 }
        let waiting = justAdded.values.filter { $0.list == list && !seen.contains($0.item.browseId ?? "") }
            .sorted { $0.at > $1.at }.map(\.item)
        if !items.isEmpty, !waiting.isEmpty {
            for w in waiting { seen.insert(w.browseId ?? w.uid) }
            items = waiting + items
        }
        // An empty answer for a list that had things is YouTube's hiccup, not an empty library:
        // what is shown stays.
        if items.isEmpty, !library[list].isEmpty {
            EngineLog.write("Kitaplık: \(list.rawValue) boş geldi; eldeki \(library[list].count) öğe kaldı")
            return
        }
        library[list] = sort.apply(items)
        guard let token = first.continuation else {
            complete.insert(list)
            EngineLog.write("Kitaplık: \(list.rawValue) \(items.count) öğe")
            return
        }
        paging.insert(list)
        pageTasks[list] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            // Called even when stopped meanwhile: it ends the paging state of this run.
            await self?.page(list, run: run, sort: sort, items: items, seen: seen,
                             token: token, ordered: first.ordered)
        }
    }

    /// The rest of `list` after its first page, at most 40 pages.
    private func page(_ list: LibraryFilter, run: UUID, sort: LibrarySort, items start: [MediaItem],
                      seen known: Set<String>, token first: String, ordered: Bool) async {
        var items = start, seen = known, token = first, pages = 1
        defer { if runs[list] == run { paging.remove(list) } }
        while pages < 40, !Task.isCancelled {
            guard let more = try? await call("more", ["token": token], as: MoreResult.self),
                  runs[list] == run else { return }
            let fresh = more.items.filter { $0.browseId != nil && list.keeps($0) && seen.insert($0.browseId ?? $0.uid).inserted }
            pages += 1
            if !fresh.isEmpty {
                items += fresh
                library[list] = sort.apply(items)
            }
            guard let next = more.continuation, next != token, !fresh.isEmpty else { break }
            token = next
        }
        guard runs[list] == run else { return }
        complete.insert(list)
        EngineLog.write("Kitaplık: \(list.rawValue) \(items.count) öğe, \(pages) sayfa"
                        + (ordered ? "" : " (YouTube sırayı almadı)"))
    }

    /// An artist unsubscribed from leaves the list at once (reading the list again right
    /// after can come back empty while YouTube catches up).
    func removeArtist(_ channelId: String) {
        library.artists.removeAll { $0.browseId == channelId }
    }

    // MARK: Keeping things in the library

    /// The library list an item belongs in: albums, playlists, followed artists, podcasts.
    nonisolated static func list(for item: MediaItem) -> LibraryFilter? {
        switch item.kind {
        case .album: return .albums
        case .playlist: return .playlists
        case .artist: return .artists
        case .podcast: return .podcasts
        default: return nil
        }
    }

    func contains(_ item: MediaItem) -> Bool {
        guard let list = Self.list(for: item), let id = item.browseId else { return false }
        return library[list].contains { $0.browseId == id }
    }

    /// Whether the menu can add the item to the library or take it out: albums, followed
    /// artists, and playlists made by others. The account's own playlists are deleted on
    /// their page instead; Beğenilen müzikler and the like stay.
    func canKeep(_ item: MediaItem) -> Bool {
        guard loggedIn, let list = Self.list(for: item), let id = item.browseId else { return false }
        switch list {
        case .albums: return id.hasPrefix("MPRE")
        case .artists: return id.hasPrefix("UC")
        case .podcasts: return id.hasPrefix("MPSP")
        case .playlists:
            let pid = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
            guard !pid.isEmpty, pid != "LM", pid != "SE", !PlaylistID.isMix(pid) else { return false }
            // In the library: only when it is known not to be the account's own (an
            // editorial one never is).
            guard contains(item), !PlaylistID.isEditorial(pid) else { return true }
            return playlistIndex[pid].map { !$0.editable } ?? false
        }
    }

    /// Adds the item to the library or takes it out (an artist: subscribe / unsubscribe).
    /// Taken out, it leaves the list at once; on failure it comes back. Returns whether it worked.
    @discardableResult
    func set(_ item: MediaItem, _ on: Bool) async -> Bool {
        guard let list = Self.list(for: item), let id = item.browseId else { return false }
        let place = library[list].firstIndex { $0.browseId == id }
        if !on {
            library[list].removeAll { $0.browseId == id }
            justAdded[id] = nil
        }
        do {
            if list == .artists {
                guard let source else { throw EngineError.notReady }
                try await source.setSubscribed(on, channelId: id, params: nil)
                return true
            }
            _ = try await call("saveToLibrary", ["browseId": id, "playlistId": item.playlistId ?? "",
                                                 "play": item.play ?? "", "on": on], as: Ignored.self)
            EngineLog.write(on ? "Kitaplığa eklendi: \(item.title)" : "Kitaplıktan kaldırıldı: \(item.title)")
            PageCache.shared.markStale { $0.hasPrefix("page|\(id)|") || $0.hasPrefix("home|") }
            if on {
                // In the list at once, then read again once YouTube has caught up.
                justAdded[id] = (list, item, Date())
                if !library[list].contains(where: { $0.browseId == id }) {
                    let sort = sorts[list] ?? .recent
                    library[list] = sort.apply([item] + library[list])
                }
                Task {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    await load(list)
                }
            }
            return true
        } catch {
            // Back where it was, if it went.
            if !on, let place, !library[list].contains(where: { $0.browseId == id }) {
                library[list].insert(item, at: min(place, library[list].count))
            }
            EngineLog.write("Kitaplık değişmedi (\(item.title)): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Which of my playlists contain a song?
    //
    // YouTube doesn't tell (its add-to-playlist data lists a few recent playlists and no
    // membership), so the app keeps its own index: the songs of every library playlist,
    // refreshed in the background at launch and updated at once on every change. It lives
    // in memory only (nothing on disk) and is rebuilt at each launch.

    /// Only playlists the account can edit count as "mine" (when that is known).
    var ownPlaylists: [IndexedPlaylist] { Self.own(playlistIndex) }

    nonisolated static func own(_ index: [String: IndexedPlaylist]) -> [IndexedPlaylist] {
        let all = Array(index.values)
        let mine = all.filter(\.editable)
        return (mine.isEmpty ? all : mine).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func playlists(containing videoId: String, title: String, artist: String) -> [IndexedPlaylist] {
        Self.playlists(in: playlistIndex, containing: videoId, title: title, artist: artist)
    }

    /// The song by its id, or as the same song under another id ("title|artist").
    nonisolated static func playlists(in index: [String: IndexedPlaylist], containing videoId: String,
                                      title: String, artist: String) -> [IndexedPlaylist] {
        let key = IndexedPlaylist.key(title: title, artist: artist)
        return own(index).filter { p in
            if p.videos.contains(videoId) { return true }
            if let key { return p.keys.contains(key) }
            return false
        }
    }

    /// The library playlists the index reads: ids without "VL"; Liked Music, Saved Episodes
    /// and mixes left out.
    nonisolated static func indexedIDs(_ playlists: [MediaItem]) -> [(id: String, item: MediaItem)] {
        playlists.compactMap { p in
            let raw = p.playlistId ?? p.browseId ?? ""
            let id = raw.hasPrefix("VL") ? String(raw.dropFirst(2)) : raw
            guard !id.isEmpty, id != "LM", id != "SE", !id.hasPrefix("RD") else { return nil }
            return (id, p)
        }
    }

    func rebuildIndex() async {
        guard loggedIn else { return }
        if indexing { indexAgain = true; return }
        indexing = true
        defer { indexing = false }
        repeat {
            indexAgain = false
            await source?.refreshLikedIndex()
            var fresh: [String: IndexedPlaylist] = [:]
            var songs = 0
            for (n, (id, item)) in Self.indexedIDs(library.playlists).enumerated() {
                // Every few playlists, let the script engine free the pages it has read
                // (otherwise memory peaks at several hundred MB during the first minute).
                if n > 0, n % 4 == 0 { source?.releaseScriptMemory() }
                guard let d = try? await call("playlistIndex", ["playlistId": id], as: PlaylistIndexData.self) else {
                    if let old = playlistIndex[id] { fresh[id] = old }
                    continue
                }
                var keys: Set<String> = []
                for t in d.tracks { if let k = IndexedPlaylist.key(title: t.t, artist: t.a) { keys.insert(k) } }
                fresh[id] = IndexedPlaylist(id: id, title: d.title.isEmpty ? item.title : d.title,
                                            thumbnail: item.thumbnail ?? d.thumbnail, editable: d.editable,
                                            videos: Set(d.tracks.map(\.v)), keys: keys)
                songs += d.tracks.count
            }
            playlistIndex = fresh
            EngineLog.write("Liste dizini: \(fresh.count) liste (\(fresh.values.filter(\.editable).count) düzenlenebilir), \(songs) şarkı")
        } while indexAgain
        // Reading every playlist leaves a lot of garbage in the script engine.
        source?.releaseScriptMemory()
    }

    /// A song just added to a playlist from the app. `key`: its "title|artist", when known.
    func indexAdd(_ playlistId: String, videoId: String, key: String?) {
        guard var p = playlistIndex[playlistId] else { return }
        p.videos.insert(videoId)
        if let key { p.keys.insert(key) }
        playlistIndex[playlistId] = p
    }
}
