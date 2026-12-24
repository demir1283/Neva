import SwiftUI
import AppKit

/// Search results. The query lives in the centered toolbar field.
///
/// YouTube Music's combined ("All") search returns only a handful of items per type, so
/// the overview also runs the per-type searches (songs, artists, albums, playlists,
/// videos) in parallel and shows their full first pages. Filtered views page further
/// as you scroll.
///
/// Recordings people uploaded themselves (old concerts, songs never released) are mostly not
/// on YouTube Music. So the last row, and a filter of its own, come from regular YouTube's
/// search, as YouTube gives them: they aren't only music.
struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d
    @ViewState var results: BrowsePage? = nil
    @ViewState var expanded: [ExpandedShelf] = []
    @ViewState var categories: BrowsePage? = nil
    @ViewState var chip: FilterChip? = nil
    @ViewState var chipItems: [MediaItem] = []
    @ViewState var chipToken: String? = nil
    @ViewState var loadingMore = false
    @ViewState var error: String? = nil
    @ViewState var lastQuery = ""
    @ViewState private var retry = 0
    @ViewState private var paging = PageReadTasks()
    @ViewState private var displayedFilter: SearchKey? = nil
    /// When the search is an artist's name: that artist's popular songs, shown first under
    /// "Songs" (YouTube Music ranks by the text, so remixes naming the artist came first).
    @ViewState var artistSongs: [MediaItem] = []
    /// The top result card's own height (as tall as its contents, not as the row): the songs
    /// beside it fill that height.
    @ViewState var topCardHeight: CGFloat = 0
    @ViewState var artistName = ""
    @ViewState private var youtube: YouTubeResults? = nil
    /// Under the YouTube filter: only videos over 20 minutes.
    @ViewState private var longOnly = false

    /// The first page of a search on regular YouTube.
    struct YouTubeResults: PageCacheContent {
        let query: String
        let items: [MediaItem]
        let continuation: String?
        var cachedItemCount: Int { items.count }
    }

    /// The filter for regular YouTube: the app's own, not one of YouTube Music's.
    static let youtubeChip = FilterChip(title: "YouTube", params: nil, browseId: "neva-youtube", selected: false)
    private var onYouTube: Bool { chip?.id == Self.youtubeChip.id && chip?.browseId == Self.youtubeChip.browseId }

    struct ExpandedShelf: Identifiable {
        let kind: Kind
        let title: String
        let section: Shelf
        let params: String
        var id: String { kind.rawValue + title }
    }

    enum Kind: String {
        /// `community`: playlists made by users. They join the playlists, after YouTube's
        /// and YouTube Music's own.
        case songs, videos, albums, artists, playlists, community, podcasts, hidden, other

        static func of(_ chipTitle: String) -> Kind {
            func t(_ topic: YTWords.Topic) -> Bool { YTWords.says(chipTitle, topic) }
            // YouTube profiles aren't offered.
            if t(.profiles) { return .hidden }
            if t(.community) { return .community }
            if t(.podcasts) { return .podcasts }
            if t(.songs) { return .songs }
            if t(.videos) { return .videos }
            if t(.albums) { return .albums }
            if t(.artists) { return .artists }
            if t(.playlists) { return .playlists }
            return .other
        }

        var order: Int {
            switch self {
            case .songs: return 0
            case .artists: return 1
            case .albums: return 2
            case .playlists: return 3
            case .community: return 3
            case .videos: return 4
            case .podcasts: return 5
            case .hidden, .other: return 6
            }
        }

        /// The row's title on the overview.
        var title: String {
            switch self {
            case .songs: return M.t("Şarkılar", "Songs")
            case .artists: return M.t("Sanatçılar", "Artists")
            case .albums: return M.t("Albümler", "Albums")
            case .playlists, .community: return M.t("Çalma listeleri", "Playlists")
            case .videos: return M.t("Videolar", "Videos")
            case .podcasts: return M.t("Podcast'ler", "Podcasts")
            case .hidden, .other: return ""
            }
        }
    }

    /// The filters shown: in a fixed order (songs, artists, albums, playlists, videos,
    /// podcasts), without profiles; "featured playlists" are just "playlists", and the
    /// community playlists are in it rather than a filter of their own.
    private var chips: [FilterChip] { results == nil ? [] : musicChips + [Self.youtubeChip] }

    private var musicChips: [FilterChip] {
        (results?.chips ?? [])
            .map { c in (c, Kind.of(c.title)) }
            .filter { $0.1 != .hidden && $0.1 != .community }
            .enumerated()
            .sorted { ($0.element.1.order, $0.offset) < ($1.element.1.order, $1.offset) }
            .map { _, pair in
                let (c, kind) = pair
                return kind == .playlists
                    ? FilterChip(title: Kind.playlists.title, params: c.params, browseId: c.browseId, selected: c.selected)
                    : c
            }
    }

    private func chip(for kind: Kind) -> FilterChip? {
        musicChips.first { Kind.of($0.title) == kind }
    }

    /// What is searched for; a pasted link isn't (Enter opens it).
    private var query: String {
        let q = app.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return LinkRoute.pasted(q) == nil ? q : ""
    }
    struct SearchKey: Equatable {
        let session: Int
        let query: String
        let chip: FilterChip?
        let refresh, retry: Int
        /// Under the YouTube filter: long videos only.
        var long = false

        func waitForTyping(after previous: String) async throws {
            if chip == nil, !query.isEmpty, query != previous {
                try await Task.sleep(nanoseconds: 280_000_000)
            }
            try Task.checkCancellation()
        }
    }

    private var searchKey: SearchKey? {
        guard app.engine.sessionID > 0, AppActivity.shared.isVisible else { return nil }
        return SearchKey(session: app.engine.sessionID, query: query, chip: chip,
                         refresh: app.refreshToken, retry: retry, long: onYouTube && longOnly)
    }

    /// The YouTube row is asked for once the music results are there.
    private struct YouTubeKey: Equatable {
        let session, refresh: Int
        let query: String
    }

    private var youtubeKey: YouTubeKey? {
        guard let key = searchKey, key.chip == nil, !key.query.isEmpty, results != nil, lastQuery == key.query else { return nil }
        return YouTubeKey(session: key.session, refresh: key.refresh, query: key.query)
    }

    /// A whole overview (the combined results and the per-type shelves), kept in memory
    /// for the last few searches (PageCache).
    struct Snapshot: PageCacheContent {
        let query: String
        let results: BrowsePage
        let expanded: [ExpandedShelf]
        let artistSongs: [MediaItem]
        let artistName: String

        /// Only a shelf from the exact filtered request has a usable page token.
        func shelf(for query: String, params: String?) -> Shelf? {
            guard self.query == query, let params, !params.isEmpty else { return nil }
            return expanded.first { $0.params == params }?.section
        }

        var cachedItemCount: Int {
            expanded.reduce(results.cachedItemCount + artistSongs.count) { $0 + $1.section.cachedItemCount }
        }
    }

    /// The artist the search names, if it is exactly an artist's name ("charlotte de witte").
    private static func namedArtist(_ query: String, _ page: BrowsePage, _ shelves: [ExpandedShelf]) -> MediaItem? {
        let key = QueueCurator.normalize(query)
        let candidates = page.sections.compactMap(\.top) + page.sections.flatMap(\.items)
            + shelves.filter { $0.kind == .artists }.flatMap(\.section.items)
        return candidates.first { $0.isArtist && $0.browseId != nil && QueueCurator.normalize($0.title) == key }
    }

    /// Songs with the artist's own first: their popular songs, then the results by them,
    /// then the rest (remixes and mentions), each song once.
    private static func artistFirst(_ popular: [MediaItem], _ found: [MediaItem], artist: String) -> [MediaItem] {
        guard !popular.isEmpty else { return found }
        let key = QueueCurator.normalize(artist)
        func byArtist(_ i: MediaItem) -> Bool { i.artists.contains { QueueCurator.normalize($0.name) == key } }
        var seen = Set<String>()
        var out: [MediaItem] = []
        for i in popular + found.filter(byArtist) + found.filter({ !byArtist($0) }) {
            if seen.insert(i.videoId ?? i.id).inserted { out.append(i) }
        }
        return out
    }

    var body: some View {
        let request = searchKey
        return ScrollView {
            // Lazy: shelves far below the window are built (and their covers loaded) only
            // when scrolled to, instead of all at once.
            LazyVStack(alignment: .leading, spacing: d.sectionGap) {
                if query.isEmpty {
                    browseAll
                } else {
                    resultsView
                }
            }
            .padding(.vertical, d.pageTop)
        }
        // What was disliked stays among the results, faded.
        .environment(\.fadesHidden, !query.isEmpty)
        .navigationTitle(query.isEmpty ? M.t("Ara", "Search") : "“\(query)”")
        .pageChrome()
        .task(id: request) {
            guard let request, request == searchKey, !Task.isCancelled else { return }
            await AccountTask.$origin.withValue(app.engine.accountEpoch) { await runSearch(request) }
        }
        .task(id: youtubeKey) {
            guard let key = youtubeKey else { return }
            await AccountTask.$origin.withValue(app.engine.accountEpoch) { await loadYouTubeRow(key) }
        }
        .onChange(of: request) { _, _ in paging.cancel() }
        .onDisappear { paging.cancel() }
    }

    // MARK: Browse

    @ViewBuilder
    private var browseAll: some View {
        if let categories {
            ForEach(categories.sections) { s in
                if s.layout == .nav { CategoryGrid(section: s) } else { ShelfView(section: s) }
            }
        } else {
            PageSkeleton(layout: .tiles)
        }
    }

    // MARK: Results

    @ViewBuilder
    private var resultsView: some View {
        FilterChips(chips: chips, selected: chip) { chip = $0 }
        if onYouTube, results != nil {
            HStack(spacing: 8) {
                ChipButton(title: M.t("Her uzunlukta", "Any length"), isOn: !longOnly) { longOnly = false }
                ChipButton(title: M.t("20 dakikadan uzun", "Over 20 minutes"), isOn: longOnly) { longOnly = true }
            }
            .padding(.horizontal, d.pad)
        }
        if let results {
            if chip == nil {
                overview(results)
            } else {
                Group {
                    if let error {
                        ErrorView(message: error) { retry += 1 }
                            .transition(.softReveal)
                    } else {
                        filteredList
                    }
                }
                .animation(.soft, value: error)
            }
            if (chip == nil && results.sections.isEmpty && youtube?.query == query && youtube?.items.isEmpty == true) ||
                (chip != nil && displayedFilter == searchKey && chipItems.isEmpty && error == nil) {
                EmptyStateView(systemImage: "magnifyingglass", title: M.t("Sonuç yok", "No results"),
                               message: M.t("“\(query)” için bir şey bulunamadı.", "Nothing found for “\(query)”."))
            }
        } else if let error {
            ErrorView(message: error) { retry += 1 }
        } else {
            PageSkeleton(layout: .search)
        }
    }

    @ViewBuilder
    private var filteredList: some View {
        // Videos as everywhere else in the app: wide 16:9 cards, not rows of a song list.
        let videos = onYouTube || Kind.of(chip?.title ?? "") == .videos
        let tracks = !videos && chipItems.contains { $0.isTrack }
        if videos {
            CardGrid(items: chipItems.map(\.asWide))
        } else if tracks {
            TrackList(items: chipItems, numbered: false, showArtwork: true, showAlbum: true,
                      onReachEnd: { loadMoreFiltered() })
                .padding(.horizontal, d.pad)
        } else {
            CardGrid(items: chipItems)
        }
        if chipToken != nil && !tracks {
            // The app's own "Daha Fazla Göster" pill, as under every other grid.
            MoreButton(expand: true, loading: loadingMore) { loadMoreFiltered() }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, d.pad)
                // YouTube's results go on by themselves when their end is scrolled to.
                .task(id: chipToken) { if onYouTube { loadMoreFiltered() } }
        } else if loadingMore {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func overview(_ page: BrowsePage) -> some View {
        let top = page.sections.first { $0.layout == .top }
        let songShelf = expanded.first { $0.kind == .songs }?.section
            ?? page.sections.first { $0.layout == .list && $0.hasTracks }
        let ytTop = top?.top
        // The top result is always an official artist or channel: YouTube Music's own pick
        // when it is one, else the first artist among the results.
        let topItem = (ytTop?.isArtist == true ? ytTop : nil)
            ?? page.sections.lazy.flatMap(\.items).first(where: { $0.isArtist })
            ?? expanded.first(where: { $0.kind == .artists })?.section.items.first(where: { $0.isArtist })
            ?? ytTop
        let headPool = (artistSongs.isEmpty ? (songShelf?.items ?? top?.items ?? []) : artistSongs)
            .filter { $0.isTrack && !Self.same($0, topItem) }
        // As many songs as fit beside the top result card (four at least); the rest are under
        // the Songs filter ("Daha Fazla Göster").
        let fitting = topItem != nil && topCardHeight > 0 ? max(4, Int(topCardHeight / d.trackRow)) : 4
        let headSongs = Array(headPool.prefix(fitting))
        let songsChip = chip(for: .songs)
        // What's already shown above doesn't come again in the rows below.
        let shownAbove = Set(headSongs.map(\.id))
        let shelves = Dictionary(expanded.map { ($0.kind, $0.section.items) }, uniquingKeysWith: { a, _ in a })
        let artists = Array((shelves[.artists] ?? []).filter { $0.isArtist && !Self.same($0, topItem) }.prefix(2))
        let albums = (shelves[.albums] ?? []).filter { !Self.same($0, topItem) }
        let playlists = Self.officialFirst((shelves[.playlists] ?? []) + (shelves[.community] ?? []))
            .filter { !Self.same($0, topItem) }
        let videos = (shelves[.videos] ?? []).filter { !Self.same($0, topItem) && !shownAbove.contains($0.id) }.map(\.asWide)

        if topItem != nil || !headSongs.isEmpty {
            VStack(alignment: .leading, spacing: d.v(8, 10)) {
                // Titles on one baseline row, content boxes below share top and bottom edges.
                HStack(alignment: .firstTextBaseline, spacing: d.v(16, 24)) {
                    if topItem != nil {
                        SectionTitle(title: M.t("En iyi sonuç", "Top result")).frame(width: d.topResult, alignment: .leading)
                    }
                    if !headSongs.isEmpty {
                        SectionTitle(title: Kind.songs.title, action: chip(for: .songs).map { c in { chip = c } })
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack(alignment: .top, spacing: d.v(16, 24)) {
                    if let item = topItem {
                        TopResultCard(item: item)
                            .frame(width: d.topResult)
                            .frame(maxHeight: .infinity)
                            // Measured on a hidden copy at its own height: the card itself
                            // stretches to the row it sits in.
                            .background(alignment: .top) {
                                TopResultCard(item: item)
                                    .frame(width: d.topResult)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .hidden()
                                    .background(GeometryReader { g in
                                        Color.clear
                                            .onAppear { if topCardHeight != g.size.height { topCardHeight = g.size.height } }
                                            .onChange(of: g.size.height) { _, h in if topCardHeight != h { topCardHeight = h } }
                                    })
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                    }
                    if !headSongs.isEmpty {
                        TrackList(items: headSongs, numbered: false, showArtwork: true, showAlbum: false, showHeader: false)
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                // The app's own "Daha Fazla Göster" pill, under the songs: opens the Songs
                // filter, as the "Şarkılar" title does.
                if !headSongs.isEmpty, let c = songsChip {
                    MoreButton(expand: true) { chip = c }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, d.pad)
        }

        if expanded.isEmpty {
            // Per-type searches still loading (or unavailable): the combined shelves.
            ForEach(page.sections.filter { s in
                s.id != top?.id && s.id != songShelf?.id && Kind.of(s.title) != .hidden
            }) { s in
                if s.hasTracks {
                    TrackListSection(section: s, limit: 4)
                } else {
                    CardCarousel(section: s)
                }
            }
        } else {
            // A search is mostly about one artist, who is the top result: the other artists
            // (two at most) and the albums share a row, the albums scrolling sideways.
            if !artists.isEmpty || !albums.isEmpty {
                HStack(alignment: .top, spacing: 0) {
                    if !artists.isEmpty {
                        VStack(alignment: .leading, spacing: d.v(8, 10)) {
                            SectionTitle(title: Kind.artists.title, action: chip(for: .artists).map { c in { chip = c } })
                            HStack(alignment: .top, spacing: d.cardGap) {
                                ForEach(artists) { a in ItemCard(item: a, width: d.card) }
                            }
                        }
                        .padding(.leading, d.pad)
                        .fixedSize()
                    }
                    if !albums.isEmpty {
                        row(.albums, albums)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            row(.playlists, playlists)
            row(.videos, videos)
        }
        if let youtube, youtube.query == query {
            let fresh = Self.onlyOnYouTube(youtube.items, page: page, shelves: expanded.map(\.section), songs: artistSongs)
            if !fresh.isEmpty {
                VStack(alignment: .leading, spacing: d.v(8, 10)) {
                    SectionTitle(title: M.t("YouTube'dan", "From YouTube")) { chip = Self.youtubeChip }
                        .padding(.horizontal, d.pad)
                    CardCarousel(section: Shelf(id: "search-youtube", title: "", strapline: nil, layout: .cards,
                                                items: fresh, more: nil, continuation: nil, top: nil))
                }
                .transition(.softReveal)
            }
        }
    }

    /// YouTube's videos without those YouTube Music's results already have.
    static func onlyOnYouTube(_ videos: [MediaItem], page: BrowsePage, shelves: [Shelf], songs: [MediaItem]) -> [MediaItem] {
        let sections = page.sections + shelves
        let known = Set((sections.flatMap(\.items) + sections.compactMap(\.top) + songs).compactMap(\.videoId))
        return videos.filter { $0.videoId.map { !known.contains($0) } ?? false }
    }

    /// A row of cards with its title; "Show all" switches to that filter.
    @ViewBuilder
    private func row(_ kind: Kind, _ items: [MediaItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: d.v(8, 10)) {
                SectionTitle(title: kind.title, action: chip(for: kind).map { c in { chip = c } })
                    .padding(.horizontal, d.pad)
                CardCarousel(section: Shelf(id: "search-\(kind.rawValue)", title: "", strapline: nil, layout: .cards,
                                            items: items, more: nil, continuation: nil, top: nil))
            }
        }
    }

    /// Playlists from YouTube and YouTube Music first, then those users made; each once.
    private static func officialFirst(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.recommendationKey).inserted }
        func official(_ i: MediaItem) -> Bool {
            i.subtitle.components(separatedBy: " • ").contains { part in
                let p = part.trimmingCharacters(in: .whitespaces).lowercased()
                return p == "youtube music" || p == "youtube"
            }
        }
        return unique.filter(official) + unique.filter { !official($0) }
    }

    /// Whether two results are the same thing (the top result also comes in its own row).
    private static func same(_ a: MediaItem, _ b: MediaItem?) -> Bool {
        guard let b else { return false }
        if let v = a.videoId, v == b.videoId { return true }
        if let id = a.browseId, id == b.browseId { return true }
        return a.id == b.id
    }

    // MARK: Loading

    static func uniqueFilters(_ chips: [FilterChip]) -> [(Kind, FilterChip, String)] {
        var seen = Set<String>()
        return chips.compactMap { chip in
            let kind = Kind.of(chip.title)
            guard let params = chip.params, !params.isEmpty,
                  ![.other, .hidden, .podcasts].contains(kind), seen.insert(params).inserted else { return nil }
            return (kind, chip, params)
        }
    }

    static func filteredShelf(query: String, params: String?, cache: PageCache,
                              fetch: @MainActor () async throws -> BrowsePage) async throws -> Shelf? {
        try Task.checkCancellation()
        let key = PageCache.search(query)
        if cache.isFresh(key), let snapshot = cache.value(key, as: Snapshot.self),
           let shelf = snapshot.shelf(for: query, params: params) {
            cache.visit(key)
            return shelf
        }
        let page = try await fetch()
        try Task.checkCancellation()
        return mainShelf(page)
    }

    private static func mainShelf(_ page: BrowsePage) -> Shelf? {
        page.sections.first { $0.layout != .top && !$0.items.isEmpty }
    }

    private static func popularSongs(_ id: String?, app: AppModel) async -> [MediaItem] {
        guard let id, app.engine.accountTask.isCurrent else { return [] }
        return await app.popularSongs(artistId: id)
    }

    private func runSearch(_ key: SearchKey) async {
        let engine = app.engine
        let account = engine.accountTask
        let q = key.query
        guard account.isCurrent, key == searchKey else { return }
        // Preserve already paged results when a covered window becomes visible.
        if key.chip != nil, displayedFilter == key { return }
        displayedFilter = nil
        error = nil
        chipItems = []
        chipToken = nil
        let previous = lastQuery
        if q != previous {
            if chip != nil { chip = nil; return }
            lastQuery = q
            longOnly = false
        }
        guard !q.isEmpty else {
            results = nil
            expanded = []
            artistSongs = []
            artistName = ""
            await loadCategories()
            return
        }
        // A search made a moment ago shows at once; past its lifetime it is run again
        // behind the results, which then change in place.
        let cacheKey = PageCache.search(q)
        var refreshing = false
        if chip == nil, let kept = PageCache.shared.value(cacheKey, as: Snapshot.self), kept.query == q {
            PageCache.shared.visit(cacheKey)
            results = kept.results
            expanded = kept.expanded
            artistSongs = kept.artistSongs
            artistName = kept.artistName
            if PageCache.shared.isFresh(cacheKey) { return }
            refreshing = true
        } else if chip == nil {
            // A new search: the loading preview until everything has come, then the whole
            // page at once (no rows dropping in, no top result changing afterwards).
            results = nil
            expanded = []
            artistSongs = []
            artistName = ""
        }
        do { try await key.waitForTyping(after: previous) } catch { return }
        guard account.isCurrent, key == searchKey else { return }
        do {
            if key.chip?.browseId == Self.youtubeChip.browseId {
                let found = try await youtubeResults(q, long: key.long, priority: .high)
                guard account.isCurrent, key == searchKey else { return }
                chipItems = found.items
                chipToken = found.continuation
                displayedFilter = key
                return
            }
            if let selected = key.chip {
                func loadShelf(_ filter: FilterChip) async throws -> Shelf? {
                    guard account.isCurrent, key == searchKey else { throw CancellationError() }
                    return try await Self.filteredShelf(query: q, params: filter.params, cache: .shared) {
                        try await engine.search(q, params: filter.params)
                    }
                }
                let main = try await loadShelf(selected)
                var found = main?.items ?? []
                var token = main?.continuation
                let kind = Kind.of(selected.title)
                if kind == .playlists,
                   let community = results?.chips.first(where: { Kind.of($0.title) == .community }),
                   community.params != selected.params,
                   let shelf = try? await loadShelf(community) {
                    found = Self.officialFirst(found + shelf.items)
                    token = shelf.continuation
                }
                guard account.isCurrent, key == searchKey else { return }
                chipItems = kind == .songs ? Self.artistFirst(artistSongs, found, artist: artistName) : found
                chipToken = token
                displayedFilter = key
                return
            }
            let r = try await engine.search(q, params: nil)
            guard account.isCurrent, key == searchKey else { return }

            // Fan out the per-type searches.
            let wanted = Self.uniqueFilters(r.chips)
            // An artist named in the search: their popular songs, asked for alongside.
            let named = Self.namedArtist(q, r, [])
            let app = self.app
            async let earlySongs = Self.popularSongs(named?.browseId, app: app)
            // All at the same time; the page shows once every one has answered.
            let collected: [ExpandedShelf] = await withTaskGroup(of: ExpandedShelf?.self) { group in
                for (kind, c, params) in wanted {
                    group.addTask { @MainActor in
                        guard account.isCurrent, let page = try? await engine.search(q, params: params),
                              let shelf = Self.mainShelf(page)
                        else { return nil }
                        return ExpandedShelf(kind: kind, title: c.title, section: shelf, params: params)
                    }
                }
                var out: [ExpandedShelf] = []
                for await e in group { if let e { out.append(e) } }
                return out
            }
            guard account.isCurrent, key == searchKey else { return }
            let all = collected.sorted { $0.kind.order < $1.kind.order }
            // The artist may only show in the artists' search.
            let artist = named ?? Self.namedArtist(q, r, all)
            var popular = await earlySongs
            if named == nil, let id = artist?.browseId {
                popular = await Self.popularSongs(id, app: app)
            }
            guard account.isCurrent, key == searchKey else { return }
            artistSongs = popular
            artistName = artist?.title ?? ""
            if refreshing {
                // Behind a kept page: it changes only if the answer did, all in one go.
                let changed = !(results?.sameContent(as: r) ?? false)
                    || all.map(\.section.contentKey) != expanded.map(\.section.contentKey)
                if changed {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        results = r
                        expanded = all
                    }
                }
            } else {
                results = r
                expanded = all
            }
            PageCache.shared.visit(cacheKey)
            PageCache.shared.store(Snapshot(query: q, results: r, expanded: all, artistSongs: popular, artistName: artist?.title ?? ""),
                                   for: cacheKey, lifetime: PageCache.Lifetime.search)
        } catch is CancellationError {
        } catch {
            if account.isCurrent, key == searchKey { self.error = error.localizedDescription }
        }
    }

    /// The first page of the search on regular YouTube; kept as long as the search itself
    /// (without the length filter).
    private func youtubeResults(_ query: String, long: Bool, priority: RequestGate.Priority) async throws -> YouTubeResults {
        let cache = PageCache.shared
        let key = PageCache.youtubeSearch(query)
        if !long, cache.isFresh(key), let kept = cache.value(key, as: YouTubeResults.self), kept.query == query {
            cache.visit(key)
            return kept
        }
        let account = app.engine.accountTask
        let feed = try await RequestGate.Priority.$forced.withValue(priority) {
            try await app.engine.youtubeSearch(query, long: long)
        }
        try Task.checkCancellation()
        guard account.isCurrent else { throw CancellationError() }
        let found = YouTubeResults(query: query, items: Self.videos(feed), continuation: feed.continuation)
        if !long {
            cache.visit(key)
            cache.store(found, for: key, lifetime: PageCache.Lifetime.search)
        }
        return found
    }

    /// The videos of an answer (mixes and playlists left out).
    nonisolated static func videos(_ feed: YouTubeFeed) -> [MediaItem] {
        feed.items.filter { !$0.mix && $0.item.videoId != nil }.map { $0.item.asWide }
    }

    /// The row under the music results. Not while the search is still being typed: a moment
    /// after its results are there.
    private func loadYouTubeRow(_ key: YouTubeKey) async {
        if youtube?.query != key.query { youtube = nil }
        if !PageCache.shared.isFresh(PageCache.youtubeSearch(key.query)) {
            do { try await Task.sleep(nanoseconds: 700_000_000) } catch { return }
        }
        guard key == youtubeKey else { return }
        do {
            let found = try await youtubeResults(key.query, long: false, priority: .normal)
            guard key == youtubeKey else { return }
            withAnimation(.soft) { youtube = found }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), key == youtubeKey else { return }
            EngineLog.write("YouTube araması alınamadı: \(error.localizedDescription)")
            youtube = YouTubeResults(query: key.query, items: [], continuation: nil)
        }
    }

    private func loadMoreFiltered() {
        guard let key = searchKey, displayedFilter == key, let token = chipToken, !loadingMore else { return }
        loadingMore = true
        paging.start(app.engine.accountTask, undo: { loadingMore = false }) { account in
            defer { if account.isCurrent { loadingMore = false } }
            guard key == searchKey, chipToken == token else { return }
            if onYouTube {
                let feed = try? await RequestGate.Priority.$forced.withValue(.high) {
                    try await app.engine.youtubeSearch(key.query, long: key.long, token: token)
                }
                guard account.isCurrent, key == searchKey, chipToken == token else { return }
                let known = Set(chipItems.compactMap(\.videoId))
                let page = feed.map { Self.videos($0) } ?? []
                let fresh = page.filter { !known.contains($0.videoId ?? "") }
                chipItems.append(contentsOf: fresh)
                // A page with nothing new ends the list, or it would ask on and on.
                chipToken = fresh.isEmpty ? nil : feed?.continuation
                return
            }
            let response = try? await app.engine.searchMore(token)
            guard account.isCurrent, key == searchKey, chipToken == token else { return }
            if let r = response {
                let known = Set(chipItems.map(\.id))
                chipItems.append(contentsOf: r.items.filter { !known.contains($0.id) })
                chipToken = r.items.isEmpty ? nil : r.continuation
            } else {
                chipToken = nil
            }
        }
    }

    private func loadCategories() async {
        guard categories == nil else { return }
        let account = app.engine.accountTask
        let loaded = try? await app.page(for: BrowseTarget(browseId: "FEmusic_moods_and_genres", params: nil, kind: .browse, title: nil))
        if account.isCurrent { categories = loaded }
    }
}

struct TopResultCard: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @ViewState var hover = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.density) private var d

    private var isHidden: Bool { app.engine.hiddenContent.hides(item) }

    var body: some View {
        let cover = d.v(92, 112)
        let hidden = isHidden
        VStack(alignment: .leading, spacing: d.v(12, 16)) {
            // An artist's photo is round, everything else's cover square.
            Artwork(url: item.thumbnail, cornerRadius: item.isArtist ? cover / 2 : 8,
                    placeholder: item.isArtist ? "person.fill" : "music.note")
                .frame(width: cover, height: cover)
                .clipShape(RoundedRectangle(cornerRadius: item.isArtist ? cover / 2 : 8, style: .continuous))
                .cardShadow(cornerRadius: item.isArtist ? cover / 2 : 8, opacity: 0.25, radius: 8, y: 3)
                .scaleEffect(hover ? 1.03 : 1)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: d.v(22, 26), weight: .bold))
                        .lineLimit(2)
                    if item.explicit { ExplicitBadge() }
                    if hidden { DislikedMark() }
                }
                HStack(spacing: 8) {
                    // What it is, as a small tag ("Sanatçı", "Single", "Şarkı").
                    Text(kindLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Capsule().fill(Color.primary.opacity(0.1)))
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(d.v(14, 18))
        .frame(maxWidth: .infinity, minHeight: d.v(160, 210), maxHeight: .infinity, alignment: .topLeading)
        .background { glow }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        .overlay(alignment: .bottomTrailing) {
            if hover {
                // An artist: their popular songs.
                PlayCircle(size: 44) {
                    if item.isArtist, let id = item.browseId { app.playPopular(artistId: id) } else { app.play(item) }
                }
                .help(item.isArtist ? M.t("Popüler şarkılarını çal", "Play their popular songs") : M.t("Çal", "Play"))
                .padding(16)
                .transition(.opacity)
            }
        }
        .animation(.soft, value: hover)
        .opacity(hidden && !hover ? HiddenFade.opacity : 1)
        .animation(.soft, value: hidden)
        .contentShape(Rectangle())
        .onHover { h in if hover != h { withAnimation(.easeOut(duration: 0.15)) { hover = h } } }
        .onTapGesture { app.open(item) }
        .contextMenu { ItemMenu(item: item) }
    }

    /// The cover's own colours spread across the card: the cover itself, much enlarged and
    /// blurred, under a thin veil so the text reads in either mode. Without a cover, the
    /// accent colour's blend.
    @ViewBuilder private var glow: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            shape.fill(Color.primary.opacity(0.05))
            if let url = item.thumbnail {
                GeometryReader { g in
                    Artwork(url: url, cornerRadius: 0, placeholder: "music.note")
                        .frame(width: g.size.width * 1.4, height: g.size.height * 1.4)
                        .offset(x: -g.size.width * 0.2, y: -g.size.height * 0.2)
                        .blur(radius: 46)
                        .saturation(1.3)
                        .opacity(scheme == .dark ? 0.62 : 0.5)
                }
                .allowsHitTesting(false)
                // The light rises from the cover's corner and settles towards the text.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: veil.opacity(0.18), location: 0.45),
                    .init(color: veil.opacity(0.42), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                Color.primary.opacity(hover ? 0.05 : 0)
            } else {
                let tones = Self.tones(of: Color.brand)
                let k: Double = scheme == .dark ? 1.25 : 0.85
                shape.fill(LinearGradient(colors: [tones.0.opacity(0.30 * k), tones.1.opacity(0.18 * k), tones.2.opacity(0.10 * k)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.fill(RadialGradient(colors: [tones.1.opacity(0.24 * k), .clear],
                                          center: .topTrailing, startRadius: 0, endRadius: 260))
                Color.primary.opacity(hover ? 0.04 : 0)
            }
        }
    }

    private var veil: Color { scheme == .dark ? .black : .white }

    /// The tag: an album's own word for itself ("Single", "EP") where its subtitle has one.
    private var kindLabel: String {
        if item.kind == .album, let first = parts.first,
           ["single", "ep", "albüm", "album"].contains(first.lowercased()) { return first }
        return item.typeLabel
    }

    private var parts: [String] {
        item.subtitle.components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// What goes beside the tag, by kind: an artist's subscribers; an album's artist and
    /// year; a song's or video's artist and length; a playlist's owner and size.
    private var meta: String {
        let typeWords: Set<String> = ["şarkı", "song", "video", "albüm", "album", "single", "ep", "sanatçı", "artist",
                                      "çalma listesi", "playlist", "podcast", "bölüm", "episode", kindLabel.lowercased()]
        var out = parts.filter { !typeWords.contains($0.lowercased()) }
        if item.isArtist {
            // "12,3 Mn abone" (or monthly listeners): the figures only.
            out = out.filter { $0.contains(where: \.isNumber) }
            return out.prefix(1).joined()
        }
        if !item.artists.isEmpty {
            let names = item.artists.map(\.name)
            out.removeAll { p in names.contains { $0.caseInsensitiveCompare(p) == .orderedSame } }
            out.insert(names.joined(separator: ", "), at: 0)
        }
        if item.isTrack, let length = item.duration, !length.isEmpty {
            out.removeAll { $0 == length }
            // A song's album is long and says little here; its length says more.
            out = Array(out.prefix(1)) + [length]
        } else if item.kind == .album, let year = item.releaseYear {
            out.removeAll { $0 == year }
            out = Array(out.prefix(1)) + [year]
        }
        return out.prefix(3).joined(separator: " · ")
    }
}

private extension TopResultCard {
    /// A colour and two neighbours of it: the hue turned a little each way, one lighter,
    /// one deeper.
    static func tones(of color: Color) -> (Color, Color, Color) {
        guard let c = NSColor(color).usingColorSpace(.deviceRGB) else { return (color, color, color) }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        func turned(_ by: CGFloat) -> CGFloat { (h + by + 1).truncatingRemainder(dividingBy: 1) }
        return (color,
                Color(hue: turned(0.07), saturation: min(1, s * 1.05), brightness: min(1, b * 1.15)),
                Color(hue: turned(-0.07), saturation: s * 0.9, brightness: b * 0.8))
    }
}
