import Foundation

/// The home page, laid out like Spotify's (rows modelled on its desktop home), built from
/// YouTube Music, regular YouTube and the app's own listening history.
///
/// Rows, top to bottom (each shown only with plenty in it):
///  1. Greeting + 8 tiles: your mixes and what you played lately.
///  2. Senin için seçildi (ten wide cards, sliding) + Tavsiye edilen istasyonlar: radios
///     of the 15 artists heard / followed most recently and the 15 listened to longest.
///     Senin için bildirimler: what the bell lists (Inbox), newest first: the regular
///     uploads of the last two weeks from the music channels you follow (artists, labels,
///     festivals; unread ones marked) and new releases of the artists you follow, each
///     release as a few of its songs spread along the row (notificationRow).
///  3. Son çalınanlar.
///  4. Hızlı seçimler: a fresh random mix each visit of YouTube Music's picks, songs from
///     your saved playlists, what you played lately, worldwide hits and old favourites.
///  5. "<Ad> için derlendi": YouTube Music's personal mixes and artist mixes.
///  6. "<Sanatçı> ile benzer diğer müzikler": the artists its fans also listen to.
///  7. En çok dinlediğin mix'ler.
///  8. Kaldığın yerden devam et: long recordings started but not finished.
///  9. YouTube Music'ten popüler listeler: editorial playlists, local and worldwide in turn.
/// 10. A second "benzer diğer müzikler" row.
/// 11. Yeni çıkanlar: the latest 20 releases of the artists you follow, the same list as on
///     the "Yeni Çıkanlar" page (NewReleases.followed).
/// 12. Uzun setler: sets in the kinds of music you listen to most (found from the titles of
///     your playlists and of the sets you played), and sets of your artists.
/// 13. Favori sanatçıların: the artists you follow.
/// 14. Living cards: one artist each, on their wide YouTube Music banner.
/// 15. Tekrar dinle, then YouTube Music's remaining rows.
///
/// Left out everywhere: "Yeniden dinleyin", community playlists, songs the history says you
/// don't want, and whatever you said not to recommend. The page is built from scratch each
/// time it is built, in steps (`build`'s `onPartial`): first from the account's YouTube Music
/// home and what the Mac has (listening history, followed artists, library), then with the
/// secondary rows, then with the bell's notifications and the long sets. HomeView keeps the
/// whole page in memory (PageCache) and decides when it is built again.
@MainActor
enum PersonalHome {
    struct LoadError: LocalizedError {
        var errorDescription: String? { M.t("Ana sayfa yüklenemedi.", "The home page couldn't be loaded.") }
    }

    /// Fewest cards a row may have; song lists need a little more.
    nonisolated static let minimumCards = 6
    nonisolated static let minimumSongs = 8

    /// What the page is made from. Phase 1 has the first four (and the library playlists
    /// read so far); the rest stays empty until phase 2 brings it.
    struct Parts {
        /// The account's YouTube Music home.
        var music: BrowsePage
        var profile: ListeningProfile
        /// The artists the account follows.
        var subs: [MediaItem]
        /// "Ayşe Y." for "Ayşe Y. için derlendi" (ownerName).
        var ownerName: String
        /// What you said not to recommend.
        var hidden: Set<String> = []
        /// Drawn once per build: what is shuffled (stations, quick picks, "Tekrar dinle")
        /// comes out the same in each step as long as what it is drawn from is the same.
        var seed: UInt64 = 0
        /// The library's playlists (their songs, and the kinds of music their titles name).
        var playlists: [MediaItem] = []
        /// "Senin için seçildi": decided once per build (lookUpPicks), then kept from step to
        /// step; nil: not decided yet (the picks row has the stations alone).
        var picks: [MediaItem]? = nil
        var feed: YouTubeFeed? = nil
        var releasesPage: BrowsePage? = nil
        var charts: BrowsePage? = nil
        /// YouTube Music's editorial playlists (editorialPlaylists).
        var editorial: [MediaItem] = []
        /// "Senin için bildirimler" (notificationRow).
        var noteItems: [MediaItem] = []
        /// "Yeni çıkanlar" (NewReleases.followed).
        var followedNew: [MediaItem] = []
        /// Songs of three saved playlists.
        var savedSongs: [MediaItem] = []
        /// Artist pages by channel id (banners, "fans also like", releases).
        var artistPages: [String: BrowsePage] = [:]
        /// Artists' square pictures by channel id (stations, mixes, picks).
        var photos: [String: String] = [:]
        /// Each pick's artists by the pick's uid, best first (pickArtists).
        var pickArtists: [String: [String]] = [:]
        var sets: (related: [YouTubeVideo], searched: [YouTubeVideo]) = ([], [])
    }

    /// Builds the page in steps. `onPartial` gets it first as soon as the account's YouTube
    /// Music home has come (with the listening history, the followed artists, what the
    /// library has read so far, and "Senin için seçildi" if it is ready 2.5 s later), then
    /// again when the secondary rows (new releases, editors' lists, artist pages, pictures)
    /// are in; what is returned has everything,
    /// the bell's notifications and the long sets too. The secondary sources start at once
    /// but wait behind the first ones at YouTube (RequestGate's normal line).
    static func build(_ engine: YTMusic, hidden: Set<String>,
                      onPartial: (@MainActor (BrowsePage) -> Void)? = nil) async throws -> BrowsePage {
        let clock = ContinuousClock()
        let started = clock.now
        async let profileTask = ListeningProfile.load()
        async let musicTask = try? engine.home(params: nil)
        // The artists you follow: the library's list (subscribedArtists waits for its first
        // page). The first step doesn't wait for it: it uses what the library has read by
        // then (on a cold start, nothing: the listening history's artists alone).
        let subsTask = Task { @MainActor in (try? await engine.subscribedArtists()) ?? [] }
        async let feedTask = secondary { try? await engine.youtubeHome() }
        // "Senin için seçildi" comes with the first step: its sources go first (new releases;
        // its artists' pictures, and the stations', in lookUpPicks).
        let releasesTask = Task { @MainActor in try? await engine.browse("FEmusic_new_releases", params: nil) }
        async let chartsTask = secondary { try? await engine.globalCharts() }
        async let uploadsTask = secondary { try? await engine.youtubeSubscriptions() }
        // The bell's list, made alongside the rest (the bell waits for this one, not another).
        async let bellTask = secondary { await Inbox.shared.latest() }
        async let editorialTask = secondary { await Self.editorialPlaylists(engine) }
        // The library's first pages (YTMusic.boot no longer waits for them).
        async let libraryTask: Void = engine.libraryReady()
        let profile = await profileTask
        let subsNow = engine.library.artists
        let wanted = Self.wanted(hidden: hidden, profile: profile)
        let hybrid = Self.artists(profile: profile, subs: subsNow, wanted: wanted).hybrid

        // Every artist's own square picture (their avatar on YouTube, not their page's
        // banner): the stations show it, and artists known only from the history, who have
        // no picture yet, get it too. Kept while the app runs; `channelPhotos` is a
        // background command (RequestGate), and the home page doesn't wait to ask again for
        // the few YouTube turns away.
        let hybridIds = hybrid.compactMap(\.browseId)
        let photosTask = Task { @MainActor in
            await RequestGate.Priority.$forced.withValue(.high) { await engine.channelPhotos(hybridIds, retry: false) }
        }
        defer {
            // Left unfinished when the build is (cancelled, or no YouTube Music home).
            subsTask.cancel()
            releasesTask.cancel()
            photosTask.cancel()
        }

        // Phase 1: what came first, shown at once.
        guard let music = await musicTask else { throw LoadError() }
        var parts = Parts(music: music, profile: profile, subs: subsNow, ownerName: Self.ownerName(engine.account?.name),
                          hidden: hidden, seed: UInt64.random(in: 0 ... .max), playlists: engine.library.playlists)
        // The picks: new releases and the official playlists on YouTube Music's home, with
        // their artists' pictures. Waited for a little (they're asked for first), not more:
        // without them by then they come with the second step.
        let early = parts
        let picksTask = Task { @MainActor () -> Picks in
            var withReleases = early
            // New releases of the artists you follow come first among the picks (the
            // library's artists, if they come in time for the first step).
            withReleases.subs = await subsTask.value(within: 1.5) ?? early.subs
            withReleases.releasesPage = await releasesTask.value
            let candidates = Self.unique(Self.pickCandidates(Self.basis(withReleases)), limit: 10)
            async let stationPhotos = photosTask.value
            var found = await Self.lookUpPicks(engine, candidates)
            found.releasesPage = withReleases.releasesPage
            found.photos.merge(await stationPhotos) { a, _ in a }
            return found
        }
        defer { picksTask.cancel() }
        if let ready = await picksTask.value(within: 2.5) {
            ready.apply(to: &parts)
        } else {
            EngineLog.write("Ana sayfa: seçimler 1. aşamaya yetişmedi")
        }
        if let first = Self.assemble(parts) {
            EngineLog.write("Ana sayfa: 1. aşama \(EngineLog.ms(since: started)), \(first.sections.count) satır")
            onPartial?(first)
        }

        // Phase 2. The artists you follow, now that the library's first page is in.
        let subs = await subsTask.value
        parts.subs = subs
        let (followed, hybridNow) = Self.artists(profile: profile, subs: subs, wanted: wanted)
        // Artist pages: banners, fans also like and releases for the cards and "benzer" rows
        // (first six of the hybrid).
        let pageIds = Array(Set(hybridNow.prefix(6).compactMap(\.browseId)))
        async let artistPagesTask = secondary { await Self.pages(engine, pageIds.map { ($0, String?.none) }) }
        // Pictures of the followed artists the first step didn't have.
        let asked = Set(hybridIds)
        let newIds = hybridNow.compactMap(\.browseId).filter { !asked.contains($0) }
        async let newPhotosTask = engine.channelPhotos(newIds, retry: false)
        // YouTube's subscriptions feed (the notifications row, and the new releases).
        let uploads = await uploadsTask
        // "Yeni çıkanlar": the latest releases of the artists you follow, the very list the
        // "Yeni Çıkanlar" page shows first (NewReleases.followed: shared with the bell's,
        // which asks at the same moment, and kept 15 minutes).
        async let followedNewTask = secondary {
            await NewReleases.followed(engine, subs: subs, uploads: uploads?.items ?? [], profile: profile, wanted: wanted)
        }
        await libraryTask
        parts.playlists = engine.library.playlists
        // Songs of three of your saved playlists, picked at random.
        let saved = parts.playlists.filter { wanted($0) && $0.browseId != nil }.shuffled().prefix(3)
        async let savedTask = secondary { await Self.pages(engine, saved.map { ($0.browseId ?? "", $0.params) }) }
        let genres = Self.topGenres(profile, playlists: parts.playlists.map(\.title), limit: 3)
        let setQueries = genres.map { "\($0) dj set" } + Self.setSearchArtists(profile, followed).prefix(2).map { "\($0) set" }
        async let setsTask = secondary {
            await Self.longSets(engine, seeds: profile.setSeeds(limit: 3).map(\.videoId), queries: setQueries)
        }

        parts.feed = await feedTask
        parts.charts = await chartsTask
        parts.editorial = await editorialTask
        parts.artistPages = Dictionary(zip(pageIds, await artistPagesTask), uniquingKeysWith: { a, _ in a })
        parts.savedSongs = (await savedTask).flatMap { $0.sections.flatMap(\.items) }.filter { $0.isTrack && wanted($0) }
        parts.followedNew = await followedNewTask
        parts.photos.merge(await newPhotosTask) { a, _ in a }
        // The picks, if they missed the first step (the same ones otherwise); with no new
        // releases or official playlists on the home page, from the editors' lists.
        var ready = await picksTask.value
        if ready.picks.isEmpty {
            var withReleases = parts
            withReleases.releasesPage = ready.releasesPage
            let candidates = Self.unique(Self.pickCandidates(Self.basis(withReleases)), limit: 10)
            var again = await secondary { await Self.lookUpPicks(engine, candidates) }
            again.releasesPage = ready.releasesPage
            again.photos.merge(ready.photos) { a, _ in a }  // the stations'
            ready = again
        }
        ready.apply(to: &parts)

        // Known now that the charts are in: the mixes' artists (their covers become the
        // artist's square picture, like YouTube Music's own artist mixes).
        parts.photos.merge(await engine.channelPhotos(Array(Set(Self.basis(parts).mixArtist.values)), retry: false)) { a, _ in a }
        if let second = Self.assemble(parts) {
            EngineLog.write("Ana sayfa: 2. aşama \(EngineLog.ms(since: started)), \(second.sections.count) satır")
            onPartial?(second)
        }

        // Last: "Senin için bildirimler" (what the bell lists, newest first) and the long sets.
        let bell = await bellTask
        parts.noteItems = await secondary { await Self.notificationRow(bell) }.filter(wanted)
        parts.sets = await setsTask
        guard let page = Self.assemble(parts) else { throw LoadError() }
        EngineLog.write("Ana sayfa: tamamı \(EngineLog.ms(since: started)), \(page.sections.count) satır")
        return page
    }

    /// "Senin için seçildi", decided: the picks, each one's artists (best first) and their
    /// pictures, and the new releases they were picked from.
    struct Picks {
        var picks: [MediaItem]
        var artists: [String: [String]]
        var photos: [String: String]
        var releasesPage: BrowsePage? = nil

        func apply(to parts: inout Parts) {
            parts.picks = picks
            parts.pickArtists = artists
            parts.photos.merge(photos) { a, _ in a }
            if parts.releasesPage == nil { parts.releasesPage = releasesPage }
        }
    }

    /// The picks' artists and their pictures (each pick's card blends its artist's own
    /// picture with the cover; a playlist names no artist of its own: the artists of its
    /// first songs stand for it). The pictures go first at YouTube, like the first step's
    /// requests (channel photos are background work otherwise).
    private static func lookUpPicks(_ engine: YTMusic, _ picks: [MediaItem]) async -> Picks {
        let artistsOf = await Self.pickArtists(engine, picks)
        func photos(_ ids: [String]) async -> [String: String] {
            await RequestGate.Priority.$forced.withValue(.high) { await engine.channelPhotos(ids, retry: false) }
        }
        // Each pick's first artist; the next ones only for picks whose first has no picture.
        var found = await photos(artistsOf.values.compactMap(\.first))
        let next = artistsOf.values.filter { ids in
            guard let first = ids.first else { return false }
            return found[first] == nil
        }.flatMap { ids in ids.dropFirst() }
        if !next.isEmpty {
            found.merge(await photos(Array(next))) { a, _ in a }
        }
        for p in picks where !(artistsOf[p.uid] ?? []).contains(where: { found[$0] != nil }) {
            EngineLog.write("Seçim kartı: sanatçı fotoğrafı yok (\(p.title), \(artistsOf[p.uid]?.count ?? 0) aday)")
        }
        return Picks(picks: picks, artists: artistsOf, photos: found)
    }

    /// Runs behind the page's first requests (RequestGate's normal line).
    private static func secondary<T>(_ work: () async throws -> T) async rethrows -> T {
        try await RequestGate.Priority.$forced.withValue(.normal) { try await work() }
    }

    /// What the page may show: not what you said not to recommend, nor songs the history
    /// says you don't want, nor community playlists. Sendable: the "Yeni çıkanlar" task
    /// running alongside uses it too.
    nonisolated static func wanted(hidden: Set<String>, profile: ListeningProfile) -> @Sendable (MediaItem) -> Bool {
        { [hidden, profile] i in
            !hidden.contains(i.recommendationKey) && !profile.isUnwanted(i.videoId) && !PersonalHome.isCommunityList(i)
        }
    }

    /// The artists you follow (Favori sanatçıların), the ones you listen to most first; and a
    /// hybrid of the 15 heard or followed most recently and the 15 listened to longest
    /// (stations, cards).
    static func artists(profile: ListeningProfile, subs: [MediaItem], wanted: (MediaItem) -> Bool)
        -> (followed: [MediaItem], hybrid: [MediaItem]) {
        let followed = subs.filter(wanted)
            .enumerated()
            .map { (i, a) -> (MediaItem, Double) in (a, profile.listened(a.title) - Double(i) * 0.001) }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
        let byKey = Dictionary(subs.map { (ListeningProfile.key($0.title), $0) }, uniquingKeysWith: { a, _ in a })
        func artistItem(_ a: ListeningProfile.HeardArtist) -> MediaItem? {
            if let s = byKey[ListeningProfile.key(a.name)] { return s }
            guard let id = a.id, id.hasPrefix("UC") else { return nil }
            // No picture from the history: what it has is the cover of a song or video played,
            // not the artist's photo (that comes from channelPhotos).
            return MediaItem(uid: "artist-\(id)", kind: .artist, title: a.name, subtitle: "", thumbnail: nil,
                             videoId: nil, browseId: id, params: nil, playlistId: nil, artists: [], album: nil,
                             duration: nil, explicit: false, play: nil, wide: false, color: nil)
        }
        let recentArtists = Self.unique(Self.interleave(profile.recentArtists(limit: 15).compactMap(artistItem),
                                                        Array(subs.prefix(15))), limit: 15)
        let topArtists = Self.unique(profile.topListened(limit: 15).compactMap(artistItem) + followed, limit: 15)
        let hybrid = Self.unique(Self.interleave(topArtists, recentArtists), limit: 30).filter { wanted($0) && $0.browseId != nil }
        return (followed, hybrid)
    }

    /// What the rows are cut from, worked out from `Parts` alone.
    struct Basis {
        var wanted: @Sendable (MediaItem) -> Bool
        var followed: [MediaItem]
        var hybrid: [MediaItem]
        /// YouTube Music's own rows, cleaned up (its personal mixes and quick picks taken out).
        var ytRows: [Shelf]
        var ytMixes: [MediaItem]
        var quick: Shelf?
        var recentSongs: [MediaItem]
        var topMixes: [MediaItem]
        var seedMixes: [MediaItem]
        /// Each mix's artist, by the mix's title.
        var mixArtist: [String: String]
        /// New releases: albums and singles, artists you listen to and follow first.
        var releases: [MediaItem]
        /// Trending songs worldwide (songs before music videos).
        var trendSongs: [MediaItem]
        /// YouTube Music's editorial playlists, the official ones on its home first.
        var editorial: [MediaItem]
        var quickItems: [MediaItem] { quick?.items ?? [] }
    }

    static func basis(_ parts: Parts) -> Basis {
        let profile = parts.profile, music = parts.music
        let wanted = Self.wanted(hidden: parts.hidden, profile: profile)
        let (followed, hybrid) = Self.artists(profile: profile, subs: parts.subs, wanted: wanted)

        // YouTube Music's rows, cleaned up.
        var ytRows: [Shelf] = music.sections.compactMap { s -> Shelf? in
            if Self.isListenAgain(s) || Self.isCommunity(s) { return nil }
            var s = s
            s.items = s.items.filter(wanted)
            // "Kitaplığınızdan": playlists and albums, not artists.
            if Self.titled(s, ["kitaplığınızdan", "kitaplığından", "from your library"]) {
                s.items = s.items.filter { $0.kind == .playlist || $0.kind == .album }
            }
            return s.items.isEmpty ? nil : s
        }
        // Its personal mixes (Beğendiğim müzikler, Tekrar Mix'i, Karışık Keşif…) move up.
        let ytMixes = ytRows.flatMap(\.items).filter { Self.isPersonalMix($0) }
        ytRows = ytRows.compactMap { s -> Shelf? in
            var s = s
            s.items.removeAll { Self.isPersonalMix($0) }
            return s.items.isEmpty ? nil : s
        }
        let quick = ytRows.firstIndex { Self.titled($0, ["hızlı seçim", "quick picks"]) }.map { ytRows.remove(at: $0) }
        // Thin rows are left out (their "more" pages are often about something else).
        ytRows = ytRows.compactMap { s -> Shelf? in
            var s = s
            s.items = s.items.filter(wanted)
            let least = s.hasTracks && s.layout == .list ? Self.minimumSongs : Self.minimumCards
            return (s.layout == .nav || s.items.count >= least) ? s : nil
        }

        let quickItems = quick?.items ?? []
        let recentSongs = profile.recent(limit: 20).map { Self.item($0) }.filter(wanted)
        var mixArtist: [String: String] = [:]
        let topMixes = profile.topArtists(limit: 12)
            .sorted { profile.listened($0.name) > profile.listened($1.name) }
            .map { a -> MediaItem in
                let m = Self.mix(name: a.name, seed: a.seed)
                if let id = Self.artistId(a.name, in: a.seed) { mixArtist[m.title] = id }
                return m
            }

        let releases = (parts.releasesPage?.sections ?? []).flatMap(\.items)
            .filter { $0.kind == .album && wanted($0) && !Self.isOld($0) }
            .enumerated()
            .map { (i, item) -> (MediaItem, Double) in (item, Self.releaseScore(item, profile, followed) - Double(i) * 0.001) }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
        let trend = (parts.charts?.sections ?? []).filter(\.hasTracks).flatMap(\.items).filter(wanted)
        let trendSongs = trend.filter { $0.kind == .song } + trend.filter { $0.kind != .song && $0.isTrack }

        // Mixes around the artists of your quick picks, one per artist.
        var mixTitles = Set(topMixes.map(\.title))
        var seedMixes: [MediaItem] = []
        for it in quickItems + recentSongs + trendSongs where seedMixes.count < 16 {
            guard let vid = it.videoId else { continue }
            let name = it.artists.first?.name ?? it.subtitle.components(separatedBy: " • ").first ?? ""
            guard !name.isEmpty, mixTitles.insert("\(name) Mix").inserted else { continue }
            seedMixes.append(Self.mix(name: name, videoId: vid, cover: it.thumbnail))
            if let id = it.artists.first?.id, id.hasPrefix("UC") { mixArtist["\(name) Mix"] = id }
        }

        let homeOfficial = music.sections.flatMap(\.items).filter { Self.isOfficial($0) }
        let editorial = Self.unique(homeOfficial + parts.editorial, limit: 60).filter(wanted)
        return Basis(wanted: wanted, followed: followed, hybrid: hybrid, ytRows: ytRows, ytMixes: ytMixes,
                     quick: quick, recentSongs: recentSongs, topMixes: topMixes, seedMixes: seedMixes,
                     mixArtist: mixArtist, releases: releases, trendSongs: trendSongs, editorial: editorial)
    }

    /// The picks' pool: new releases first (seven at most), editors' playlists after them
    /// (`unique(…, limit: 10)` of it: the picks). The picks row is the first to take from
    /// the page's pool, so it shows them all.
    static func pickCandidates(_ b: Basis) -> [MediaItem] {
        Array(b.releases.prefix(7)) + Array(b.editorial.prefix(10))
    }

    /// The page from what `parts` holds; rows without enough in them are left out (nil:
    /// nothing to show).
    static func assemble(_ parts: Parts) -> BrowsePage? {
        let b = basis(parts)
        let profile = parts.profile, wanted = b.wanted, photos = parts.photos

        var used = Set<String>()
        func take(_ items: [MediaItem], limit: Int) -> [MediaItem] {
            var out: [MediaItem] = []
            for item in items where out.count < limit {
                if used.insert(item.recommendationKey).inserted { out.append(item) }
            }
            return out
        }
        func shelf(_ id: String, _ title: String, _ subtitle: String?, _ items: [MediaItem],
                   limit: Int, minimum: Int = PersonalHome.minimumCards, layout: ShelfLayout = .cards,
                   top: MediaItem? = nil) -> Shelf? {
            let fresh = take(items, limit: limit)
            guard fresh.count >= minimum else { return nil }
            return Shelf(id: "home-\(id)", title: title, strapline: subtitle, layout: layout,
                         items: fresh, more: nil, continuation: nil, top: top)
        }

        // The mixes' covers: their artist's square picture, when it came.
        func withArtistPhoto(_ m: MediaItem) -> MediaItem {
            guard let id = b.mixArtist[m.title], let photo = photos[id] else { return m }
            var m = m
            m.thumbnail = photo
            return m
        }
        let topMixes = b.topMixes.map(withArtistPhoto)
        let seedMixes = b.seedMixes.map(withArtistPhoto)
        let quickItems = b.quickItems, recentSongs = b.recentSongs
        // Artists known only from the history get their own square picture when it came;
        // otherwise they show their name alone.
        let artists = b.hybrid.map { a -> MediaItem in
            guard a.thumbnail == nil, let id = a.browseId, let photo = photos[id] else { return a }
            var withPhoto = a
            withPhoto.thumbnail = photo
            return withPhoto
        }
        let empty = BrowsePage(header: nil, chips: [], sections: [], continuation: nil)
        let artistPages = artists.prefix(6).map { a in a.browseId.flatMap { parts.artistPages[$0] } ?? empty }
        // Stations on the artist's profile photo (YouTube Music's own picture of an artist is
        // often a crop of their banner); without one, the picture they have. In a new order
        // each build: the artists you listen to most and lately are likelier to come first,
        // but none is always first.
        var stationDraw = SeededRandom(seed: parts.seed)
        let stations = Self.weightedShuffle(artists, using: &stationDraw).map { a -> MediaItem in
            var station = Self.station(a)
            if let id = a.browseId, let photo = photos[id] { station.thumbnail = photo }
            return station
        }

        // Long sets: in the kinds of music you listen to most, or naming your artists.
        let genres = Self.topGenres(profile, playlists: parts.playlists.map(\.title), limit: 3)
        let names = Self.listenedNames(profile, b.followed, quickItems + recentSongs)
            .union(genres.map { QueueCurator.normalize($0) })
        let sets = Self.rank(
            (parts.sets.related + (parts.sets.searched + (parts.feed?.items ?? [])).filter { Self.mentions($0, names) })
                .filter { !$0.mix && $0.seconds >= QueueCurator.setSeconds && wanted($0.item) },
            profile).map(\.item)

        var page: [Shelf] = []

        // 1. Tiles: shortcuts, so what they show may appear again below.
        var tilePool: [MediaItem] = Array(b.ytMixes.prefix(4))
        tilePool.append(contentsOf: topMixes.prefix(2))
        tilePool.append(contentsOf: recentSongs)
        tilePool.append(contentsOf: b.ytMixes.dropFirst(4))
        tilePool.append(contentsOf: seedMixes)
        tilePool.append(contentsOf: quickItems)
        let tiles = Self.unique(tilePool, limit: 8)
        if tiles.count >= 4 {
            page.append(Shelf(id: "home-tiles", title: Self.greeting(), strapline: nil, layout: .shortcuts,
                              items: tiles, more: nil, continuation: nil, top: nil))
        }

        // 2. One pick at a time + stations, right under the tiles. The picks as decided
        // (lookUpPicks); until then the stations alone.
        var picks = take(parts.picks ?? [], limit: 10)
        picks = picks.map { p in
            // The first of its artists that has a picture.
            guard let photo = (parts.pickArtists[p.uid] ?? []).compactMap({ photos[$0] }).first else { return p }
            var p = p
            p.avatar = photo
            return p
        }
        if !picks.isEmpty || stations.count >= 4 {
            page.append(Shelf(id: "home-picks", title: M.t("Tavsiye edilen istasyonlar", "Recommended stations"),
                              strapline: nil, layout: .picks,
                              items: picks + (stations.count >= 4 ? stations : []), more: nil, continuation: nil, top: nil))
        }

        // Notifications: under the picks, newest first.
        if let s = shelf("notifications", M.t("Senin için bildirimler", "Notifications for you"), nil, parts.noteItems, limit: 20, minimum: 2) { page.append(s) }
        // 3.
        if let s = shelf("recent", M.t("Son çalınanlar", "Recently played"), nil, recentSongs, limit: 20) { page.append(s) }
        // 4. Quick picks: a random mix, every source represented, two songs per artist at most.
        let favourites = (profile.allTime(limit: 30) + profile.favourites(limit: 30)).map { Self.item($0) }.filter(wanted)
        var quickDraw = SeededRandom(seed: parts.seed &+ 1)
        let picksList = Self.randomMix([
            (quickItems.filter(wanted), 6), (parts.savedSongs, 6), (recentSongs, 4), (b.trendSongs, 4), (favourites, 4),
        ], perArtist: 2, limit: 24, using: &quickDraw)
        if picksList.count >= Self.minimumSongs {
            let quick = b.quick
            page.append(Shelf(id: quick?.id ?? "home-quick", title: quick?.title ?? M.t("Hızlı seçimler", "Quick picks"),
                              strapline: quick?.strapline, layout: .list, items: picksList,
                              more: nil, continuation: nil, top: nil))
        }
        // 5.
        if let s = shelf("compiled", M.t("\(parts.ownerName) için derlendi", "Compiled for \(parts.ownerName)"), nil, b.ytMixes + seedMixes, limit: 24) { page.append(s) }
        // 6.
        if let first = artists.first, let p = artistPages.first,
           let s = Self.similarShelf(first, p.sections, wanted, shelf) { page.append(s) }
        // 7.
        if let s = shelf("topmixes", M.t("En çok dinlediğin mix'ler", "Your top mixes"), nil, topMixes, limit: 12) { page.append(s) }
        // 8.
        if let s = shelf("continue", M.t("Kaldığın yerden devam et", "Jump back in"), nil,
                         profile.unfinished(limit: 20).map { Self.item($0) }.filter(wanted), limit: 20) { page.append(s) }
        // 9.
        if let s = shelf("editorial", M.t("YouTube Music'ten popüler listeler", "Popular playlists from YouTube Music"), nil, b.editorial, limit: 30) { page.append(s) }
        // 10.
        if artists.count > 1, artistPages.count > 1,
           let s = Self.similarShelf(artists[1], artistPages[1].sections, wanted, shelf) { page.append(s) }
        // 11.–13.
        // Shown exactly as on the "Yeni Çıkanlar" page (not thinned against the other rows).
        if !parts.followedNew.isEmpty {
            page.append(Shelf(id: "home-releases", title: M.t("Yeni çıkanlar", "New releases"), strapline: nil, layout: .cards,
                              items: parts.followedNew, more: nil, continuation: nil, top: nil))
        }
        if let s = shelf("sets", M.t("Uzun setler", "Long sets"), nil, sets, limit: 30) { page.append(s) }
        if let s = shelf("artists", M.t("Favori sanatçıların", "Your favourite artists"), nil, b.followed, limit: 30) { page.append(s) }
        // 14. Living cards.
        if let s = Self.spotlight(Array(artists.prefix(6)), artistPages, wanted) { page.append(s) }
        // 15.
        var againDraw = SeededRandom(seed: parts.seed &+ 2)
        if let s = shelf("again", M.t("Tekrar dinle", "Listen again"), nil,
                         profile.favourites(limit: 40).shuffled(using: &againDraw).map { Self.item($0) }.filter(wanted),
                         limit: 16, minimum: Self.minimumSongs, layout: .list) { page.append(s) }
        page += b.ytRows

        guard !page.isEmpty else { return nil }
        return BrowsePage(header: nil, chips: parts.music.chips, sections: page, continuation: nil)
    }

    // MARK: - Artist rows and cards

    /// "Ayşe Y." from the account name (as Spotify writes it), or "Senin".
    static func ownerName(_ name: String?) -> String {
        let parts = (name ?? "").split(separator: " ").map(String.init)
        guard let first = parts.first else { return M.t("Senin", "you") }
        if parts.count > 1, let initial = parts.last?.first { return "\(first) \(initial)." }
        return first
    }

    /// An artist's radio card.
    private static func station(_ artist: MediaItem, title: String? = nil, subtitle: String? = nil) -> MediaItem {
        MediaItem(uid: "station-\(artist.recommendationKey)", kind: .artistRadio, title: title ?? artist.title,
                  subtitle: subtitle ?? M.t("\(artist.title) ve benzer sanatçılar", "\(artist.title) and similar artists"), thumbnail: artist.thumbnail,
                  videoId: nil, browseId: artist.browseId, params: nil, playlistId: nil, artists: [],
                  album: nil, duration: nil, explicit: false, play: nil, wide: false, color: nil)
    }

    /// From an artist page: similar artists, playlists it's on, its albums and singles.
    static func similarParts(_ sections: [Shelf], _ wanted: (MediaItem) -> Bool)
        -> (artists: [MediaItem], playlists: [MediaItem], releases: [MediaItem]) {
        let items = sections.flatMap(\.items).filter(wanted)
        return (items.filter(\.isArtist), items.filter { $0.kind == .playlist }, items.filter { $0.kind == .album })
    }

    /// Other artists the artist's fans listen to (never the artist's own releases).
    private static func similarShelf(_ artist: MediaItem, _ sections: [Shelf], _ wanted: (MediaItem) -> Bool,
                                     _ shelf: (String, String, String?, [MediaItem], Int, Int, ShelfLayout, MediaItem?) -> Shelf?) -> Shelf? {
        let own = ListeningProfile.key(artist.title)
        let items = similarParts(sections, wanted).artists.filter {
            $0.browseId != artist.browseId && ListeningProfile.key($0.title) != own
        }
        return shelf("similar-\(artist.recommendationKey)", M.t("\(artist.title) ile benzer diğer müzikler", "More like \(artist.title)"), nil,
                     items, 24, minimumCards, .similar, artist)
    }

    /// Living cards, one artist each (no artist twice), on the artist's wide banner: their
    /// radio, or a release for their fans. An even count, for two columns.
    private static func spotlight(_ artists: [MediaItem], _ pages: [BrowsePage], _ wanted: (MediaItem) -> Bool) -> Shelf? {
        var cards: [(String, MediaItem)] = []
        for (i, artist) in artists.enumerated() where i < pages.count {
            let page = pages[i]
            let banner = page.header?.style == .artist ? page.header?.thumbnail : nil
            let parts = similarParts(page.sections, wanted)
            if i % 2 == 1, var release = parts.releases.first ?? parts.playlists.first {
                release.banner = banner
                cards.append((M.t("\(artist.title) hayranları için", "For fans of \(artist.title)"), release))
            } else {
                var radio = station(artist, title: M.t("\(artist.title) Radyosu", "\(artist.title) Radio"),
                                    subtitle: M.t("\(artist.title) ve benzer sanatçılarla kesintisiz müzik", "Non-stop music from \(artist.title) and similar artists"))
                radio.banner = banner
                cards.append((M.t("\(artist.title) ile benzer diğer müzikler", "More like \(artist.title)"), radio))
            }
        }
        let count = cards.count - cards.count % 2
        guard count >= 2 else { return nil }
        let chosen = Array(cards.prefix(count))
        return Shelf(id: "home-spotlight", title: "", strapline: chosen.map { $0.0 }.joined(separator: "\n"),
                     layout: .spotlight, items: chosen.map { $0.1 }, more: nil, continuation: nil, top: nil)
    }

    // MARK: - Sources

    /// Pages fetched side by side, in the order asked (a failed one comes back empty).
    // MARK: Notifications

    static let notificationDays = 14

    /// "Senin için bildirimler": the regular uploads (not Shorts, Mixes or clips under a
    /// minute) of the last two weeks from the music channels you follow, newest first, from
    /// YouTube's subscriptions feed. The bell itself carries almost only Shorts, so it only
    /// marks the uploads it announced and you haven't read.
    ///
    /// Also the bell's list at the top right (Inbox).
    ///
    /// A channel counts as music when you follow it as an artist on YouTube Music, when you
    /// listened to it in the app, or when its video is in YouTube's Music category (looked
    /// up once per channel, newest uploads first, and kept a week: MusicChannels).
    static func notificationItems(_ engine: YTMusic, _ notes: [YouTubeNotification], uploads: [YouTubeVideo],
                                          artistIds: Set<String>, heardIds: Set<String>) async -> [MediaItem] {
        var seen = Set<String>()
        let recent = uploads.filter { u in
            guard !u.mix, u.seconds >= 60, let age = u.ageDays, age <= Double(notificationDays),
                  u.channelId != nil, let v = u.item.videoId else { return false }
            return seen.insert(v).inserted
        }
        guard !recent.isEmpty else {
            EngineLog.write("Bildirimler: abonelik akışında (\(uploads.count) video) son \(notificationDays) günden normal yükleme yok")
            return []
        }

        // One video of each channel not decided yet.
        func decided(_ channel: String) -> Bool {
            artistIds.contains(channel) || heardIds.contains(channel) || engine.musicChannels[channel] != nil
        }
        var channelOfLookup: [String: String] = [:]
        for u in recent {
            guard let c = u.channelId, let v = u.item.videoId, !decided(c),
                  !channelOfLookup.values.contains(c) else { continue }
            channelOfLookup[v] = c
        }
        let lookups = Array(channelOfLookup.keys.sorted { a, b in
            (recent.firstIndex { $0.item.videoId == a } ?? 0) < (recent.firstIndex { $0.item.videoId == b } ?? 0)
        }.prefix(40))
        let infos = await videoInfos(engine, lookups)
        var answered = 0
        for (v, info) in infos {
            guard let c = channelOfLookup[v], let category = info.category else { continue }
            answered += 1
            if engine.musicChannels[c] == nil {
                engine.musicChannels[c] = ["music", "müzik"].contains(category.lowercased(with: Locale(identifier: "tr_TR")))
            }
        }
        if answered > 0 { engine.musicChannels.save() }

        let unread = Set(notes.filter { !$0.read }.compactMap(\.videoId))
        var notMusic = 0
        let items = recent.compactMap { u -> MediaItem? in
            guard let c = u.channelId, let v = u.item.videoId else { return nil }
            guard artistIds.contains(c) || heardIds.contains(c) || engine.musicChannels[c] == true else {
                notMusic += 1
                return nil
            }
            var item = MediaItem(uid: "note-\(v)", kind: .video, title: u.item.title,
                                 subtitle: [u.channel, Self.uploadAge(u.ageDays)].filter { !$0.isEmpty }.joined(separator: " • "),
                                 thumbnail: u.item.thumbnail, videoId: v, browseId: nil, params: nil, playlistId: nil,
                                 artists: u.item.artists.isEmpty ? [ArtistRef(name: u.channel, id: c)] : u.item.artists,
                                 album: nil, duration: u.item.duration,
                                 explicit: false, play: u.item.play, wide: true, color: nil)
            item.avatar = u.avatar
            item.unread = unread.contains(v) ? true : nil
            return item
        }
        EngineLog.write("Bildirimler: \(recent.count) yükleme (son \(notificationDays) gün), \(lookups.count) kanal sorgusu "
                        + "(\(answered) yanıt), müzik olmayan \(notMusic), rafta \(items.count); "
                        + "\(artistIds.count) sanatçı, \(heardIds.count) dinlenen kanal")
        return items
    }

    /// "Senin için bildirimler": the bell's list as it is (newest first: uploads of the music
    /// channels you follow, new releases of the artists you follow), a video as itself and a
    /// release as its songs, three at most (a single: its song). A release's first song takes
    /// its place; the others come further on, among what came after it, so one release
    /// doesn't fill the row. Album pages come from memory when opened lately.
    static func notificationRow(_ bell: [MediaItem]) async -> [MediaItem] {
        let releases = bell.filter { $0.kind == .album && $0.browseId != nil }.prefix(12)
        var songsOf: [String: [MediaItem]] = [:]
        await withTaskGroup(of: (String, [MediaItem]).self) { group in
            for r in releases {
                guard let id = r.browseId else { continue }
                group.addTask { @MainActor in
                    let target = BrowseTarget(browseId: id, params: nil, kind: .album, title: r.title)
                    let page = try? await YTMusic.shared.page(for: target)
                    let songs = (page?.sections.flatMap(\.items) ?? []).filter(\.isTrack).prefix(3).map { t -> MediaItem in
                        var song = t
                        if song.thumbnail == nil { song.thumbnail = r.thumbnail }
                        if song.album == nil { song.album = AlbumRef(name: r.title, id: id) }
                        if song.artists.isEmpty { song.artists = r.artists }
                        song.subtitle = r.subtitle
                        song.avatar = r.avatar
                        song.unread = r.unread
                        return song
                    }
                    return (id, Array(songs))
                }
            }
            for await (id, songs) in group where !songs.isEmpty { songsOf[id] = songs }
        }
        let groups = bell.map { item -> [MediaItem] in
            guard item.kind == .album, let id = item.browseId, let songs = songsOf[id] else { return [item] }
            return songs
        }
        let row = sprinkle(groups)
        EngineLog.write("Senin için bildirimler: \(bell.count) bildirim, \(songsOf.count) yeni çıkış şarkılarıyla, \(row.count) kart")
        return row
    }

    /// The groups in order, each one's first item in its place and the rest held back: each
    /// of them three places after the one before it (two other items in between), or at the
    /// end when the row runs out first.
    nonisolated static func sprinkle<T>(_ groups: [[T]]) -> [T] {
        var out: [T] = []
        var held: [(at: Int, item: T)] = []
        func letOut() {
            while let i = held.indices.filter({ held[$0].at <= out.count }).min(by: { held[$0].at < held[$1].at }) {
                out.append(held.remove(at: i).item)
            }
        }
        for group in groups {
            letOut()
            guard let first = group.first else { continue }
            let place = out.count
            out.append(first)
            for (k, item) in group.dropFirst().enumerated() { held.append((place + 3 * (k + 1), item)) }
        }
        out.append(contentsOf: held.sorted { $0.at < $1.at }.map(\.item))
        return out
    }

    /// "Bugün", "Dün", "3 gün önce".
    private static func uploadAge(_ days: Double?) -> String {
        guard let days else { return "" }
        switch Int(days) {
        case ..<1: return M.t("Bugün", "Today")
        case 1: return M.t("Dün", "Yesterday")
        case let n: return M.t("\(n) gün önce", "\(n) days ago")
        }
    }

    private static func videoInfos(_ engine: YTMusic, _ ids: [String]) async -> [String: YouTubeVideoInfo] {
        await withTaskGroup(of: (String, YouTubeVideoInfo?).self) { group in
            for id in ids { group.addTask { (id, await engine.youtubeVideoInfo(id)) } }
            var out: [String: YouTubeVideoInfo] = [:]
            for await (id, info) in group { if let info { out[id] = info } }
            return out
        }
    }

    static func loadNotifications(_ engine: YTMusic) async -> NotificationFeed? {
        do {
            return try await engine.youtubeNotifications(days: notificationDays)
        } catch {
            EngineLog.write("Bildirimler alınamadı: \(error.localizedDescription)")
            return nil
        }
    }

    static func pages(_ engine: YTMusic, _ targets: [(String, String?)]) async -> [BrowsePage] {
        let empty = BrowsePage(header: nil, chips: [], sections: [], continuation: nil)
        return await withTaskGroup(of: (Int, BrowsePage).self) { group in
            for (i, t) in targets.enumerated() where !t.0.isEmpty {
                // Through the page cache: a page opened lately (or fetched for the last home
                // page) isn't fetched again, and one fetched here opens at once later.
                let target = BrowseTarget(browseId: t.0, params: t.1, kind: Self.pageKind(t.0), title: nil)
                group.addTask { @MainActor in (i, (try? await engine.page(for: target)) ?? empty) }
            }
            var out = [BrowsePage](repeating: empty, count: targets.count)
            for await (i, p) in group { out[i] = p }
            return out
        }
    }

    /// What kind of page a browse id is (artist, album or playlist), for its cache entry.
    nonisolated static func pageKind(_ browseId: String) -> MediaKind {
        if browseId.hasPrefix("VL") { return .playlist }
        if browseId.hasPrefix("MPRE") { return .album }
        return .artist
    }

    /// Sets similar to the ones you finished (`related`), and searches (genres you listen to,
    /// your artists) for long videos (`searched`, still checked against what you listen to).
    private static func longSets(_ engine: YTMusic, seeds: [String], queries: [String])
        async -> (related: [YouTubeVideo], searched: [YouTubeVideo]) {
        await withTaskGroup(of: (Int, [YouTubeVideo]).self) { group in
            for (i, id) in seeds.enumerated() {
                group.addTask { (i, (try? await engine.youtubeRelated(id))?.items ?? []) }
            }
            for (j, query) in queries.enumerated() {
                group.addTask { (10 + j, (try? await engine.youtubeSearch(query, long: true))?.items ?? []) }
            }
            var parts: [(Int, [YouTubeVideo])] = []
            for await part in group { parts.append(part) }
            parts.sort { $0.0 < $1.0 }
            return (parts.filter { $0.0 < 10 }.flatMap { $0.1 }, parts.filter { $0.0 >= 10 }.flatMap { $0.1 })
        }
    }

    /// Kinds of music, most specific first (normalised, as in titles).
    private static let genreWords = [
        "melodic techno", "melodic house", "afro house", "organic house", "deep house", "tech house",
        "progressive house", "indie dance", "minimal techno", "hard techno", "peak time techno",
        "nu disco", "drum and bass", "psytrance", "lo fi", "lofi", "downtempo", "chillout", "chill house",
        "techno", "house", "trance", "dubstep", "ambient", "jazz", "soul", "funk", "disco", "hip hop",
        "rap", "trap", "turkce pop", "arabesk", "pop", "rock", "metal", "edm", "chill",
    ]

    /// The kinds of music you listen to most, from the titles of your playlists and of what
    /// you played (sets count most: their titles usually name the genre).
    private static func topGenres(_ profile: ListeningProfile, playlists: [String], limit: Int) -> [String] {
        var counts: [String: Double] = [:]
        func count(_ text: String, _ weight: Double) {
            var hay = " " + QueueCurator.normalize(text) + " "
            for g in genreWords where hay.contains(" \(g) ") {
                counts[g, default: 0] += weight
                hay = hay.replacingOccurrences(of: " \(g) ", with: " ")
            }
        }
        for title in playlists { count(title, 2) }
        for t in profile.tracks.values where !t.disliked && t.score > 0 {
            count(t.title, t.isSet ? 3 : 1)
        }
        return counts.filter { $0.value >= 1 }.sorted { $0.value > $1.value }.prefix(limit).map { $0.key }
    }

    /// Who to search sets for: the most listened artists, or the first ones you follow.
    private static func setSearchArtists(_ profile: ListeningProfile, _ followed: [MediaItem]) -> [String] {
        var names = profile.topArtists(limit: 3).map { $0.name }
        for a in followed where names.count < 3 && !names.contains(a.title) { names.append(a.title) }
        return names
    }

    /// Artist names (normalised) from your history, the artists you follow and your picks.
    private static func listenedNames(_ profile: ListeningProfile, _ followed: [MediaItem], _ songs: [MediaItem]) -> Set<String> {
        var names = Set(profile.topListened(limit: 60).map { QueueCurator.normalize($0.name) })
        names.formUnion(followed.map { QueueCurator.normalize($0.title) })
        for s in songs { names.formUnion(s.artists.map { QueueCurator.normalize($0.name) }) }
        return names.filter { $0.count >= 3 }
    }

    /// Whether a YouTube video names one of these artists in its title or channel.
    private static func mentions(_ v: YouTubeVideo, _ names: Set<String>) -> Bool {
        let hay = " " + QueueCurator.normalize(v.item.title + " " + v.channel) + " "
        return names.contains { hay.contains(" \($0) ") }
    }

    /// YouTube Music's editorial ("RDCLAK…") playlists, local and worldwide in turn: the
    /// explore, charts and mood / genre pages here, and the explore and mood / genre pages as
/// shown in the US.
    private static func editorialPlaylists(_ engine: YTMusic) async -> [MediaItem] {
        async let local = editorialFrom(engine, region: nil)
        async let world = editorialFrom(engine, region: "US")
        let (l, w) = await (local, world)
        return unique(interleave(l, w), limit: 80)
    }

    private static func editorialFrom(_ engine: YTMusic, region: String?) async -> [MediaItem] {
        async let explore = try? engine.browse("FEmusic_explore", params: nil, region: region)
        // Charts only here: worldwide ones come from the global charts fetched for the page.
        async let charts = Self.localCharts(engine, region)
        async let moods = try? engine.browse("FEmusic_moods_and_genres", params: nil, region: region)
        let categories = Array(((await moods)?.sections ?? []).flatMap { Array($0.items.prefix(2)) }
            .compactMap { c -> (String, String?)? in c.browseId.map { ($0, c.params) } }
            .prefix(4))
        let categoryItems = await withTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (i, c) in categories.enumerated() {
                group.addTask {
                    (i, ((try? await engine.browse(c.0, params: c.1, region: region))?.sections ?? []).flatMap(\.items))
                }
            }
            var out: [(Int, [MediaItem])] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        var lists: [[MediaItem]] = [
            ((await explore)?.sections ?? []).flatMap(\.items),
            ((await charts)?.sections ?? []).flatMap(\.items),
        ]
        lists += categoryItems
        let official = lists.map { $0.filter { isOfficial($0) } }
        // Round robin over the sources, so no single page fills the row.
        var out: [MediaItem] = []
        for i in 0..<(official.map(\.count).max() ?? 0) {
            for list in official where i < list.count { out.append(list[i]) }
        }
        return unique(out, limit: 60)
    }

    private static func localCharts(_ engine: YTMusic, _ region: String?) async -> BrowsePage? {
        guard region == nil else { return nil }
        return try? await engine.browse("FEmusic_charts", params: nil)
    }

    // MARK: - Mixing

    static func interleave(_ a: [MediaItem], _ b: [MediaItem]) -> [MediaItem] {
        var out: [MediaItem] = []
        for i in 0..<max(a.count, b.count) {
            if i < a.count { out.append(a[i]) }
            if i < b.count { out.append(b[i]) }
        }
        return out
    }

    /// The items in a random order where each one's chance to come early falls with its place
    /// in the list: the first ones are likelier to stay ahead, none is always first. (Each
    /// item draws u in (0, 1] and is ranked by u^(1/w), its weight w = 1 / (place + 2).)
    nonisolated static func weightedShuffle<T>(_ items: [T], using rng: inout some RandomNumberGenerator) -> [T] {
        items.enumerated()
            .map { i, item -> (Double, T) in
                let u = Double.random(in: Double.leastNonzeroMagnitude...1, using: &rng)
                return (pow(u, Double(i + 2)), item)
            }
            .sorted { $0.0 > $1.0 }
            .map(\.1)
    }

    /// Each item once, in order.
    static func unique(_ items: [MediaItem], limit: Int) -> [MediaItem] {
        var keys = Set<String>()
        var out: [MediaItem] = []
        for it in items where out.count < limit {
            if keys.insert(it.recommendationKey).inserted { out.append(it) }
        }
        return out
    }

    /// Each item once, at most `perArtist` per artist.
    private static func varied(_ items: [MediaItem], perArtist: Int, limit: Int) -> [MediaItem] {
        var keys = Set<String>()
        var counts: [String: Int] = [:]
        var out: [MediaItem] = []
        for it in items where out.count < limit {
            guard keys.insert(it.recommendationKey).inserted else { continue }
            let artist = ListeningProfile.key(it.artists.first?.name ?? it.subtitle.components(separatedBy: " • ").first ?? "")
            guard counts[artist, default: 0] < perArtist else { continue }
            counts[artist, default: 0] += 1
            out.append(it)
        }
        return out
    }

    /// A random mix: a share from each source (shuffled), topped up from what's left, then
    /// shuffled again so the sources are spread out.
    private static func randomMix(_ sources: [([MediaItem], Int)], perArtist: Int, limit: Int,
                                  using rng: inout some RandomNumberGenerator) -> [MediaItem] {
        var first: [MediaItem] = []
        var rest: [MediaItem] = []
        for (items, share) in sources {
            let shuffled = items.shuffled(using: &rng)
            first += shuffled.prefix(share)
            rest += shuffled.dropFirst(share)
        }
        return varied(first + rest.shuffled(using: &rng), perArtist: perArtist, limit: limit).shuffled(using: &rng)
    }

    // MARK: - Release dates

    /// Whether a YouTube upload ("CamelPhat - Loving Me (Official Visualiser)") is this
    /// release ("Loving Me").
    static func sameTitle(_ release: String, _ upload: String) -> Bool {
        func core(_ t: String) -> String {
            var t = QueueCurator.stripDecorations(t)
            if let r = t.range(of: " - ") { t = String(t[r.upperBound...]) }
            return QueueCurator.normalize(t)
        }
        let a = core(release), b = core(upload)
        guard a.count >= 2, b.count >= 2 else { return false }
        return a == b || (a.count >= 4 && b.contains(a)) || (b.count >= 4 && a.contains(b))
    }

    /// The year shown with a release ("Single • 2024"), if any.
    static func year(_ item: MediaItem) -> Int? {
        item.subtitle.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .filter { $0.count == 4 }
            .compactMap { Int($0) }
            .first { (1950...2100).contains($0) }
    }

    /// Out this year (or last year, in January and February).
    static func isRecent(_ item: MediaItem, now: Date = Date()) -> Bool {
        guard let y = year(item) else { return false }
        let cal = Calendar.current
        let thisYear = cal.component(.year, from: now)
        return y >= thisYear || (y == thisYear - 1 && cal.component(.month, from: now) <= 2)
    }

    /// Shows a year before last year.
    static func isOld(_ item: MediaItem, now: Date = Date()) -> Bool {
        guard let y = year(item) else { return false }
        return y < Calendar.current.component(.year, from: now) - 1
    }

    // MARK: - Page bits

    /// "Günaydın", "İyi günler"… as Spotify greets by the time of day.
    static func greeting(_ date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return M.t("Günaydın", "Good morning")
        case 12..<18: return M.t("İyi günler", "Good afternoon")
        case 18..<23: return M.t("İyi akşamlar", "Good evening")
        default: return M.t("İyi geceler", "Good night")
        }
    }

    /// How much a release is "yours": artists you listen to, and artists you follow.
    static func releaseScore(_ item: MediaItem, _ profile: ListeningProfile, _ followed: [MediaItem]) -> Double {
        var names = item.artists.map(\.name)
        if names.isEmpty {
            names = item.subtitle.components(separatedBy: " • ").first?
                .components(separatedBy: CharacterSet(charactersIn: ",&")) ?? []
        }
        let keys = Set(followed.map { ListeningProfile.key($0.title) })
        return names.map { name -> Double in
            let n = name.trimmingCharacters(in: .whitespaces)
            return profile.affinity(n) + (keys.contains(ListeningProfile.key(n)) ? 1 : 0)
        }.max() ?? 0
    }

    // MARK: - Which rows and items

    static func titled(_ s: Shelf, _ words: [String]) -> Bool {
        let title = s.title.lowercased(with: Locale(identifier: "tr_TR"))
        return words.contains { title.contains($0) }
    }

    /// YouTube Music's "Yeniden dinleyin" / "Listen again".
    private static func isListenAgain(_ s: Shelf) -> Bool { titled(s, ["yeniden dinle", "listen again"]) }

    /// "Topluluktan" / "From the community".
    private static func isCommunity(_ s: Shelf) -> Bool { titled(s, ["topluluk", "community"]) }

    /// A playlist made by some other YouTube user (shown with its view count); those belong
    /// in search results only.
    nonisolated static func isCommunityList(_ item: MediaItem) -> Bool {
        guard item.kind == .playlist, !isOfficial(item) else { return false }
        let sub = item.subtitle.lowercased(with: Locale(identifier: "tr_TR"))
        return sub.contains("görüntüleme") || sub.contains(" views") || sub.contains("izlenme")
    }

    /// YouTube Music's mixes for this account: liked songs, supermixes, discovery mixes.
    private static func isPersonalMix(_ item: MediaItem) -> Bool {
        let id = item.playlistId ?? item.browseId ?? ""
        return id.contains("RDTMAK") || id == "LM" || id == "VLLM"
    }

    /// The artists whose picture each pick's card may show, by the pick's uid, best first:
    /// its own artists, or for a playlist (no artist page of its own) the artists of its
    /// songs in order — several, as some have no picture (or no channel) of their own.
    private static func pickArtists(_ engine: YTMusic, _ picks: [MediaItem]) async -> [String: [String]] {
        var out: [String: [String]] = [:]
        var lookups: [(uid: String, browseId: String)] = []
        for p in picks {
            let own = p.artists.map(\.id).filter { $0.hasPrefix("UC") }
            if !own.isEmpty {
                out[p.uid] = own
            } else if let b = p.browseId ?? p.playlistId {
                // A playlist's page is its "VL" id ("RDCLAK…" alone isn't a page).
                lookups.append((p.uid, b.hasPrefix("RD") || b.hasPrefix("PL") ? "VL" + b : b))
            }
        }
        let found = await withTaskGroup(of: (String, [String]).self) { group in
            for l in lookups {
                group.addTask { @MainActor in
                    // Through the page cache: a list opened lately isn't fetched again.
                    let target = BrowseTarget(browseId: l.browseId, params: nil, kind: .playlist, title: nil)
                    let page = try? await engine.page(for: target)
                    var ids: [String] = []
                    for track in (page?.sections ?? []).flatMap(\.items) where track.isTrack {
                        for a in track.artists where a.id.hasPrefix("UC") && !ids.contains(a.id) {
                            ids.append(a.id)
                        }
                        if ids.count >= 3 { break }
                    }
                    return (l.uid, ids)
                }
            }
            var ids: [String: [String]] = [:]
            for await (uid, list) in group { if !list.isEmpty { ids[uid] = list } }
            return ids
        }
        out.merge(found) { a, _ in a }
        return out
    }

    /// YouTube Music's editorial playlists ("RDCLAK…").
    nonisolated static func isOfficial(_ item: MediaItem) -> Bool {
        (item.playlistId ?? item.browseId ?? "").contains("RDCLAK")
    }

    // MARK: - Category pages

    /// Rows that are about the listener, not the category.
    private static let personalTitles = [
        "yeniden dinle", "tekrar dinle", "listen again", "sizin için", "senin için", "for you",
        "derlenen", "topluluk", "community",
    ]

    /// A mood / genre page (Rahatlama, Uyku…): only what fits the category — YouTube
    /// Music's official playlists and songs — without the personal rows (Yeniden dinleyin,
    /// Sizin için derlenenler) and community playlists.
    static func categoryPage(_ page: BrowsePage) -> BrowsePage {
        var out = page
        out.sections = page.sections.compactMap { s -> Shelf? in
            if s.layout == .nav { return s }
            if titled(s, personalTitles) { return nil }
            var s = s
            s.items = s.items.filter { Self.isOfficial($0) || $0.kind == .song }
            return s.items.count >= 3 ? s : nil
        }
        if out.sections.contains(where: { $0.layout != .nav }) { return out }
        // Nothing official there: at least leave out the personal rows.
        out.sections = page.sections.filter { !titled($0, personalTitles) }
        return out
    }

    // MARK: - Helpers

    /// YouTube's order, nudged by how much the history likes each channel or artist.
    private static func rank(_ list: [YouTubeVideo], _ profile: ListeningProfile) -> [YouTubeVideo] {
        let n = Double(max(list.count, 1))
        return list.enumerated()
            .map { (i, v) -> (YouTubeVideo, Double) in
                (v, (n - Double(i)) / n + 0.5 * min(2, max(-2, profile.affinity(v.channel))))
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }

    private static func item(_ t: ListeningProfile.Track) -> MediaItem {
        let song = t.type == QueueCurator.song
        let artists = zip(t.artists, t.artistIds).map { ArtistRef(name: $0.0, id: $0.1) }
        return MediaItem(uid: "home-again-\(t.videoId)", kind: song ? .song : .video, title: t.title,
                         subtitle: t.artists.joined(separator: ", "),
                         thumbnail: t.cover ?? "https://i.ytimg.com/vi/\(t.videoId)/hqdefault.jpg",
                         videoId: t.videoId, browseId: nil, params: nil, playlistId: nil, artists: artists,
                         album: nil, duration: nil, explicit: false, play: endpoint(t.videoId, nil),
                         wide: !song, color: nil)
    }

    /// The id of `name` among the seed song's artists (YouTube Music's artist channel).
    private static func artistId(_ name: String, in seed: ListeningProfile.Track) -> String? {
        let key = ListeningProfile.key(name)
        guard let i = seed.artists.firstIndex(where: { ListeningProfile.key($0) == key }),
              seed.artistIds.indices.contains(i), seed.artistIds[i].hasPrefix("UC") else { return nil }
        return seed.artistIds[i]
    }

    /// A radio started from the artist's best-liked song.
    private static func mix(name: String, seed: ListeningProfile.Track) -> MediaItem {
        mix(name: name, videoId: seed.videoId, cover: seed.cover)
    }

    /// A radio around an artist, started from one of their songs.
    private static func mix(name: String, videoId: String, cover: String?) -> MediaItem {
        MediaItem(uid: "home-mix-\(videoId)", kind: .mix, title: "\(name) Mix",
                  subtitle: M.t("\(name) ve benzerleri", "\(name) and similar artists"),
                  thumbnail: cover ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg",
                  videoId: nil, browseId: nil, params: nil, playlistId: "RDAMVM" + videoId, artists: [],
                  album: nil, duration: nil, explicit: false, play: endpoint(videoId, "RDAMVM" + videoId),
                  wide: false, color: nil)
    }

    private static func endpoint(_ videoId: String, _ playlistId: String?) -> String {
        var w: [String: String] = ["videoId": videoId]
        if let playlistId { w["playlistId"] = playlistId }
        let data = (try? JSONSerialization.data(withJSONObject: ["watchEndpoint": w])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
