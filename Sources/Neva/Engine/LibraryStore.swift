import Foundation
import Observation

/// What the store needs from the engine: whether an account is signed in, the data
/// script's commands (after start-up, errors logged), and two things that
/// stay with the engine (Liked Music's index belongs to the ratings; the script's memory).
@MainActor
protocol LibrarySource: CommandSource {
    var loggedIn: Bool { get }
    /// Reads Liked Music's songs again (for the player's like button).
    func refreshLikedIndex() async
    /// Lets the data script free the pages it has read.
    func releaseScriptMemory()
}

/// The account's library (playlists, albums, followed artists, podcasts: paged, sortable)
/// and the index of which library playlist holds which song.
///
/// Views observe one category at a time. Full snapshots are for aggregate readers.
@MainActor @Observable
final class LibraryStore {
    @MainActor @Observable
    fileprivate final class Category {
        var items: [MediaItem] = []
        var paging = false
        var sort: LibrarySort

        init(_ list: LibraryFilter) { sort = .saved(list) }
    }

    private let playlists = Category(.playlists)
    private let albums = Category(.albums)
    private let artists = Category(.artists)
    private let podcasts = Category(.podcasts)

    private func category(_ list: LibraryFilter) -> Category {
        switch list {
        case .playlists: return playlists
        case .albums: return albums
        case .artists: return artists
        case .podcasts: return podcasts
        }
    }

    func items(in list: LibraryFilter) -> [MediaItem] { category(list).items }
    func isPaging(_ list: LibraryFilter) -> Bool { category(list).paging }
    func order(for list: LibraryFilter) -> LibrarySort { category(list).sort }

    var library: LibraryData {
        LibraryData(playlists: playlists.items, albums: albums.items, artists: artists.items, podcasts: podcasts.items)
    }
    private(set) var loading = false
    /// Bumped after any playlist change: open playlist pages reload, the sidebar refreshes.
    private(set) var playlistRevision = 0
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
    // Keep edits made while a page is in flight, scoped to that load.
    @ObservationIgnored private var edited: [LibraryFilter: Set<String>] = [:]
    @ObservationIgnored private var revisions: [LibraryFilter: Int] = [:]
    @ObservationIgnored private var displayedOrder: [LibraryFilter: LibrarySort] = [:]
    @ObservationIgnored private var indexing = false
    @ObservationIgnored private var indexAgain = false
    /// How long to leave YouTube alone before asking again for a page that came empty.
    private let retryAfter: Duration
    /// How long after a list is first read it is read once more (a fifth of it for a very
    /// short one). A busy YouTube leaves items out of a page without a word: 3 playlists of
    /// 22, 75 artists of 86.
    private let confirmAfter: Duration
    /// What a list held as its reload began, and the second readings under way.
    @ObservationIgnored private var before: [LibraryFilter: [MediaItem]] = [:]
    @ObservationIgnored private var confirmTasks: [LibraryFilter: Task<Void, Never>] = [:]

    init(retryAfter: Duration = .seconds(3), confirmAfter: Duration = .seconds(15)) {
        self.retryAfter = retryAfter
        self.confirmAfter = confirmAfter
    }

    private var loggedIn: Bool { source?.loggedIn ?? false }

    func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type = T.self) async throws -> T {
        guard let source else { throw EngineError.notReady }
        let epoch = generation
        let result = try await source.call(name, args, as: type)
        guard generation == epoch else { throw CancellationError() }
        return result
    }

    @ObservationIgnored private var generation = 0

    /// Invalidate outstanding loads before dropping the account's data.
    func clear() {
        generation += 1
        for task in pageTasks.values { task.cancel() }
        pageTasks = [:]
        for task in confirmTasks.values { task.cancel() }
        confirmTasks = [:]
        before = [:]
        runs = [:]
        edited = [:]
        revisions = [:]
        displayedOrder = [:]
        justAdded = [:]
        complete = []
        for list in LibraryFilter.allCases {
            let state = category(list)
            if state.paging { state.paging = false }
            if !state.items.isEmpty { state.items = [] }
        }
        playlistIndex = [:]
        indexing = false
        indexAgain = false
        loading = false
    }

    // MARK: Lists

    /// Every library list: waits for the first pages; the rest come in behind them,
    /// `pagingAfter` seconds later (at start-up the home page has the connection first).
    /// The followed artists' are read at once: new releases, the bell and the stations are
    /// made from the whole list, not from its first 25.
    func loadAll(pagingAfter delay: TimeInterval = 0) async {
        guard loggedIn else { return }
        let epoch = generation
        loading = true
        defer { if generation == epoch { loading = false } }
        await withTaskGroup(of: Void.self) { group in
            for list in LibraryFilter.allCases {
                group.addTask { @MainActor in
                    guard self.generation == epoch, !Task.isCancelled else { return }
                    await self.load(list, pagingAfter: list == .artists ? 0 : delay)
                }
            }
        }
    }

    /// Waits until every library list has been read to the end (or given up on).
    func pagesDone() async {
        let epoch = generation
        for list in LibraryFilter.allCases where generation == epoch { await pagesDone(list) }
    }

    /// The same for one list.
    func pagesDone(_ list: LibraryFilter) async {
        let epoch = generation
        while generation == epoch, let task = pageTasks[list] {
            await task.value
            // A first-page task may have handed off to a continuation.
            if pageTasks[list] == task { pageTasks[list] = nil }
        }
    }

    /// Shows `list` in `sort`. A–Z and Z–A of a list read to the end need no new request.
    func sort(_ list: LibraryFilter, _ sort: LibrarySort) {
        guard order(for: list) != sort else { return }
        category(list).sort = sort
        sort.save(for: list)
        let local = sort != .recent && complete.contains(list)
        let run = begin(list)
        if !local { complete.remove(list) }
        pageTasks[list] = Task { [weak self] in
            guard let self, self.runs[list] == run, !Task.isCancelled else { return }
            if local {
                await self.publish(list, run: run, sort: sort)
            } else {
                await self.loadFirst(list, run: run, delay: 0)
            }
        }
    }

    private func begin(_ list: LibraryFilter) -> UUID {
        let run = UUID()
        runs[list] = run
        pageTasks.removeValue(forKey: list)?.cancel()
        confirmTasks.removeValue(forKey: list)?.cancel()
        // A reload that replaces one still under way is held against what that one began with.
        if complete.contains(list) || before[list]?.isEmpty ?? true { before[list] = category(list).items }
        edited[list] = []
        if isPaging(list) { category(list).paging = false }
        return run
    }

    /// A nil page reorders the current list. Retry against the latest snapshot
    /// if a local edit happened while the worker was sorting.
    @discardableResult
    private func publish(_ list: LibraryFilter, run: UUID, sort: LibrarySort,
                         page: [MediaItem]? = nil, append: Bool = false) async -> Bool {
        while runs[list] == run, !Task.isCancelled {
            let revision = revisions[list]
            var input = page
            if let ids = edited[list], !ids.isEmpty, let page {
                let unchanged = page.filter { !ids.contains($0.browseId ?? $0.uid) }
                input = append ? unchanged : category(list).items.filter { ids.contains($0.browseId ?? $0.uid) } + unchanged
            }
            if append, sort == .recent, let input {
                if !input.isEmpty { category(list).items.append(contentsOf: input) }
                return true
            }
            let changes = await sort.changes(from: category(list).items, page: input, append: append)
            guard runs[list] == run, !Task.isCancelled else { return false }
            guard revisions[list] == revision else { continue }
            if let changes { category(list).items = changes }
            displayedOrder[list] = sort
            return true
        }
        return false
    }

    func load(_ list: LibraryFilter, pagingAfter delay: TimeInterval = 0) async {
        await loadFirst(list, run: begin(list), delay: delay)
    }

    private func loadFirst(_ list: LibraryFilter, run: UUID, delay: TimeInterval, again: Bool = false) async {
        guard runs[list] == run, !Task.isCancelled else { return }
        complete.remove(list)
        let sort = order(for: list)
        let answer = try? await call("libraryPage", ["browseId": list.browseId, "params": sort.params],
                                     as: LibraryPage.self)
        guard runs[list] == run, !Task.isCancelled else { return }
        // Nothing (now and then YouTube answers so for a list that isn't empty): asked once
        // more a moment later, behind what waits for the first pages. Podcasts are left
        // out: most libraries have none.
        if answer?.items.isEmpty ?? true, !again, list != .podcasts {
            EngineLog.write("Kitaplık: \(list.rawValue) \(answer == nil ? "alınamadı" : "boş geldi"); yeniden sorulacak")
            pageTasks[list] = Task { [weak self, retryAfter] in
                try? await Task.sleep(for: retryAfter)
                guard let self, self.runs[list] == run, !Task.isCancelled else { return }
                await self.loadFirst(list, run: run, delay: 0, again: true)
            }
            return
        }
        guard let first = answer else { return }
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
        if items.isEmpty, !category(list).items.isEmpty {
            EngineLog.write("Kitaplık: \(list.rawValue) boş geldi; eldeki \(category(list).items.count) öğe kaldı")
            return
        }
        guard await publish(list, run: run, sort: sort, page: items) else { return }
        guard let token = first.continuation else {
            complete.insert(list)
            EngineLog.write("Kitaplık: \(list.rawValue) \(items.count) öğe")
            await finished(list, run: run, sort: sort)
            return
        }
        let ordered = first.ordered
        category(list).paging = true
        pageTasks[list] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            // Called even when stopped meanwhile: it ends the paging state of this run.
            await self?.page(list, run: run, sort: sort, seen: seen,
                             token: token, ordered: ordered)
        }
    }

    /// The rest of `list` after its first page, at most 40 pages.
    private func page(_ list: LibraryFilter, run: UUID, sort: LibrarySort,
                      seen known: Set<String>, token first: String, ordered: Bool) async {
        var seen = known, token = first, pages = 1, again = false
        defer { if runs[list] == run { category(list).paging = false } }
        while pages < 40, !Task.isCancelled {
            let answer = try? await call("more", ["token": token], as: MoreResult.self)
            guard runs[list] == run, !Task.isCancelled else { return }
            // YouTube said there was more, then sent nothing: not the list's end yet. Asked
            // once more; empty again, it is taken as the end.
            if answer?.items.isEmpty ?? true, !again {
                again = true
                EngineLog.write("Kitaplık: \(list.rawValue) \(pages + 1). sayfa \(answer == nil ? "alınamadı" : "boş geldi"); yeniden sorulacak")
                try? await Task.sleep(for: retryAfter)
                continue
            }
            guard let more = answer else { return }
            again = false
            let fresh = more.items.filter { $0.browseId != nil && list.keeps($0) && seen.insert($0.browseId ?? $0.uid).inserted }
            pages += 1
            if !fresh.isEmpty {
                guard await publish(list, run: run, sort: sort, page: fresh, append: true) else { return }
            }
            guard let next = more.continuation, next != token, !fresh.isEmpty else { break }
            token = next
        }
        guard runs[list] == run, !Task.isCancelled else { return }
        complete.insert(list)
        EngineLog.write("Kitaplık: \(list.rawValue) \(category(list).items.count) öğe, \(pages) sayfa"
                        + (ordered ? "" : " (YouTube sırayı almadı)"))
        await finished(list, run: run, sort: sort)
    }

    /// A list was read to its end. What it held before and lacks now stays for the moment
    /// (one item gone is taken as removed elsewhere); then, or when this was its first
    /// reading, it is read once more.
    private func finished(_ list: LibraryFilter, run: UUID, sort: LibrarySort) async {
        let old = before.removeValue(forKey: list) ?? []
        guard list != .podcasts, runs[list] == run else { return }
        let now = category(list).items
        let ids = Set(now.map(Self.key)), touched = edited[list] ?? []
        var missing = old.filter { !ids.contains(Self.key($0)) && !touched.contains(Self.key($0)) }
        if missing.count < 2 { missing = [] }
        guard old.isEmpty || !missing.isEmpty else { return }
        if !missing.isEmpty {
            EngineLog.write("Kitaplık: \(list.rawValue) \(missing.count) öğe eksik geldi; tutuldu, yeniden sorulacak")
            let kept = Set(missing.map(Self.key))
            guard await publish(list, run: run, sort: sort,
                                page: Self.joined(now, old.filter { ids.contains(Self.key($0)) || kept.contains(Self.key($0)) })) else { return }
        }
        let doubtful = Set(missing.map(Self.key))
        let wait = now.count < 10 || !missing.isEmpty ? confirmAfter / 5 : confirmAfter
        confirmTasks[list] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            await self?.confirm(list, run: run, sort: sort, doubtful: doubtful)
        }
    }

    /// The second reading, behind the scenes: adds what the first one lacked, and drops the
    /// `doubtful` ones it lacks too.
    private func confirm(_ list: LibraryFilter, run: UUID, sort: LibrarySort, doubtful: Set<String>) async {
        guard runs[list] == run, !Task.isCancelled else { return }
        let revision = revisions[list]
        // Changed here meanwhile: YouTube's answer may be older than the change.
        guard let found = await readAll(list, sort), runs[list] == run, !Task.isCancelled,
              revisions[list] == revision else { return }
        let ids = Set(found.map(Self.key))
        let shown = category(list).items
        let kept = shown.filter { ids.contains(Self.key($0)) || !doubtful.contains(Self.key($0)) }
        let all = Self.joined(kept, found)
        guard all.count != shown.count || kept.count != shown.count else { return }
        EngineLog.write("Kitaplık: \(list.rawValue) ikinci okumada \(found.count) öğe; \(shown.count) → \(all.count)")
        await publish(list, run: run, sort: sort, page: all)
    }

    /// The whole list, without showing it on the way; nil when it can't be read.
    private func readAll(_ list: LibraryFilter, _ sort: LibrarySort) async -> [MediaItem]? {
        guard let first = try? await call("libraryPage", ["browseId": list.browseId, "params": sort.params],
                                          as: LibraryPage.self), !first.items.isEmpty else { return nil }
        var seen = Set<String>()
        var out = first.items.filter { list.keeps($0) && seen.insert(Self.key($0)).inserted }
        var token = first.continuation, pages = 1
        while let current = token, pages < 40, !Task.isCancelled {
            guard let more = try? await call("more", ["token": current], as: MoreResult.self) else { break }
            let fresh = more.items.filter { $0.browseId != nil && list.keeps($0) && seen.insert(Self.key($0)).inserted }
            guard !fresh.isEmpty else { break }
            out += fresh
            pages += 1
            token = more.continuation == current ? nil : more.continuation
        }
        return out
    }

    nonisolated private static func key(_ item: MediaItem) -> String { item.browseId ?? item.uid }

    /// Both readings' items, each once, in the longer one's order: what only the other has
    /// goes after the item it followed there.
    nonisolated static func joined(_ a: [MediaItem], _ b: [MediaItem]) -> [MediaItem] {
        let (long, short) = a.count >= b.count ? (a, b) : (b, a)
        var out = long, ids = Set(long.map(key))
        for (i, item) in short.enumerated() where ids.insert(key(item)).inserted {
            let place = i == 0 ? 0 : (out.firstIndex { key($0) == key(short[i - 1]) }.map { $0 + 1 } ?? out.count)
            out.insert(item, at: place)
        }
        return out
    }

    /// An artist unsubscribed from leaves the list at once (reading the list again right
    /// after can come back empty while YouTube catches up).
    private func removeArtist(_ channelId: String) {
        recordEdit(.artists, channelId)
        if let index = artists.items.firstIndex(where: { $0.browseId == channelId }) {
            artists.items.remove(at: index)
        }
    }

    private func recordEdit(_ list: LibraryFilter, _ id: String) {
        revisions[list, default: 0] += 1
        if !complete.contains(list) { edited[list]?.insert(id) }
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
        return category(list).items.contains { $0.browseId == id }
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

    /// Subscribes to / unsubscribes from an artist's channel (YouTube Music's "Abone ol").
    /// The library's artist list (subscriptions) is refreshed afterwards.
    func setSubscribed(_ on: Bool, channelId: String, params: String?) async throws {
        let epoch = generation
        var args: [String: Any] = ["channelId": channelId, "on": on]
        if let params { args["params"] = params }
        _ = try await call("subscribe", args, as: Ignored.self)
        guard generation == epoch else { throw CancellationError() }
        EngineLog.write(on ? "Abone olundu: \(channelId)" : "Abonelik iptal: \(channelId)")
        // The home page (favourite artists, stations, new releases) and the artist's page.
        PageCache.shared.markStale { $0.hasPrefix("home|") }
        PageCache.shared.forget { $0.hasPrefix("page|\(channelId)|") }
        // Unsubscribed: the artist just leaves the list. Reading the list again right after
        // can come back empty while YouTube catches up, so only a new artist is read for.
        if on {
            Task {
                guard generation == epoch else { return }
                await load(.artists)
            }
        } else {
            removeArtist(channelId)
        }
    }

    /// Adds the item to the library or takes it out (an artist: subscribe / unsubscribe).
    /// Taken out, it leaves the list at once; on failure it comes back. Returns whether it worked.
    @discardableResult
    func set(_ item: MediaItem, _ on: Bool) async -> Bool {
        guard let list = Self.list(for: item), let id = item.browseId else { return false }
        let epoch = generation
        let originalRun = runs[list]
        let place = category(list).items.firstIndex { $0.browseId == id }
        if !on {
            recordEdit(list, id)
            if let place { category(list).items.remove(at: place) }
            justAdded[id] = nil
        }
        do {
            if list == .artists {
                try await setSubscribed(on, channelId: id, params: nil)
                return true
            }
            _ = try await call("saveToLibrary", ["browseId": id, "playlistId": item.playlistId ?? "",
                                                 "play": item.play ?? "", "on": on], as: Ignored.self)
            guard generation == epoch else { return false }
            EngineLog.write(on ? "Kitaplığa eklendi: \(item.title)" : "Kitaplıktan kaldırıldı: \(item.title)")
            PageCache.shared.markStale { $0.hasPrefix("page|\(id)|") || $0.hasPrefix("home|") }
            if on {
                // In the list at once, then read again once YouTube has caught up.
                justAdded[id] = (list, item, Date())
                if !category(list).items.contains(where: { $0.browseId == id }) {
                    recordEdit(list, id)
                    let order = displayedOrder[list] ?? .recent
                    let index = order.insertionIndex(for: item, in: category(list).items)
                    category(list).items.insert(item, at: index)
                }
                Task {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard generation == epoch else { return }
                    await load(list)
                }
            }
            return true
        } catch {
            guard generation == epoch else { return false }
            // Back where it was, if it went.
            if !on, let place, !category(list).items.contains(where: { $0.browseId == id }) {
                recordEdit(list, id)
                let order = displayedOrder[list] ?? .recent
                let index = order == .recent || runs[list] == originalRun ? min(place, category(list).items.count)
                    : order.insertionIndex(for: item, in: category(list).items)
                category(list).items.insert(item, at: index)
            }
            EngineLog.write("Kitaplık değişmedi (\(item.title)): \(error.localizedDescription)")
            return false
        }
    }

    func playlistsChanged(reindex: Bool = true) {
        PageCache.shared.markStale { $0.hasPrefix("page|VL") || $0.hasPrefix("page|FEmusic_li") }
        playlistRevision += 1
        let epoch = generation
        Task {
            guard epoch == generation else { return }
            await loadAll()
            guard epoch == generation else { return }
            await pagesDone()
            if reindex, epoch == generation { await rebuildIndex() }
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
        let epoch = generation
        indexing = true
        defer { if generation == epoch { indexing = false } }
        repeat {
            indexAgain = false
            await source?.refreshLikedIndex()
            guard generation == epoch else { return }
            var fresh: [String: IndexedPlaylist] = [:]
            var songs = 0
            for (n, (id, item)) in Self.indexedIDs(playlists.items).enumerated() {
                guard generation == epoch else { return }
                // Every few playlists, let the script engine free the pages it has read
                // (otherwise memory peaks at several hundred MB during the first minute).
                if n > 0, n % 4 == 0 { source?.releaseScriptMemory() }
                guard let d = try? await call("playlistIndex", ["playlistId": id], as: PlaylistIndexData.self) else {
                    if let old = playlistIndex[id] { fresh[id] = old }
                    continue
                }
                // Cut short: what was read before is better.
                if d.complete == false, let old = playlistIndex[id], old.videos.count >= d.tracks.count {
                    fresh[id] = old
                    continue
                }
                var keys: Set<String> = []
                for t in d.tracks { if let k = IndexedPlaylist.key(title: t.t, artist: t.a) { keys.insert(k) } }
                fresh[id] = IndexedPlaylist(id: id, title: d.title.isEmpty ? item.title : d.title,
                                            thumbnail: item.thumbnail ?? d.thumbnail, editable: d.editable,
                                            videos: Set(d.tracks.map(\.v)), keys: keys)
                songs += d.tracks.count
            }
            guard generation == epoch else { return }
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
