import Foundation

/// Page inputs accumulated across loading phases. The listening profile and
/// recommendation filter belong to the shared HomeRecommendations context.
struct HomeParts {
    /// The account's YouTube Music home.
    var music: BrowsePage
    /// The artists the account follows.
    var subs: [MediaItem]
    /// The artists the stations are drawn from, kept from the first step on (nil: `subs`).
    var stationSubs: [MediaItem]? = nil
    /// "Ayşe Y." for "Ayşe Y. için derlendi" (ownerName).
    var ownerName: String
    /// Drawn once per build: what is shuffled (stations, quick picks, "Tekrar dinle")
    /// comes out the same in each step as long as what it is drawn from is the same.
    var seed: UInt64 = 0
    /// The library's playlists (their songs, and the kinds of music their titles name).
    var playlists: [MediaItem] = []
    /// "Senin için seçildi": decided once per build (HomePicks.candidates), then kept from
    /// step to step; nil: not decided yet (the row keeps their place beside the stations).
    var picks: [MediaItem]? = nil
    var feed: YouTubeFeed? = nil
    /// YouTube Music's history ("Son çalınanlar").
    var history: BrowsePage? = nil
    var charts: BrowsePage? = nil
    /// The account's country's charts, read only when the stations need them.
    var localCharts: BrowsePage? = nil
    /// YouTube Music's editorial playlists (editorialPlaylists).
    var editorial: [MediaItem] = []
    /// "Senin için bildirimler" (notificationRow).
    var noteItems: [MediaItem] = []
    /// "Yeni çıkanlar" (NewReleases.followed).
    var followedNew: [MediaItem] = []
    /// Songs of three saved playlists.
    var savedSongs: [MediaItem] = []
    /// Artist pages by channel id ("fans also like").
    var artistPages: [String: BrowsePage] = [:]
    /// Artists' square pictures by channel id (stations, mixes, picks).
    var photos: [String: String] = [:]
    var sets: (related: [YouTubeVideo], searched: [YouTubeVideo]) = ([], [])
}

@MainActor
enum HomeAssembly {
    /// Fewest cards a row may have; song lists need a little more.
    nonisolated private static let minimumCards = 6
    nonisolated private static let minimumSongs = 8
    nonisolated private static let fewestAgain = 4
    /// Fewest stations beside the showcase.
    nonisolated static let fewestStations = 4

    /// What the rows are cut from, worked out from `HomeParts` alone.
    struct Basis {
        let context: HomeRecommendations
        var followed: [MediaItem]
        var hybrid: [MediaItem]
        /// The recommended stations' artists (HomeRecommendations.stationArtists).
        var stationArtists: [MediaItem]
        /// YouTube Music's own rows, cleaned up (its personal mixes and quick picks taken out).
        var ytRows: [Shelf]
        var ytMixes: [MediaItem]
        var quick: Shelf?
        var recentSongs: [MediaItem]
        /// YouTube Music's own "Yeniden dinleyin".
        var again: Shelf?
        var topMixes: [MediaItem]
        var seedMixes: [MediaItem]
        /// Each mix's artist, by the mix's title.
        var mixArtist: [String: String]
        /// Trending songs worldwide (songs before music videos).
        var trendSongs: [MediaItem]
        /// YouTube Music's editorial playlists, the official ones on its home first.
        var editorial: [MediaItem]
        var quickItems: [MediaItem] { quick?.items ?? [] }
    }

    static func basis(_ parts: HomeParts, context: HomeRecommendations) -> Basis {
        let profile = context.profile, music = parts.music
        let wanted = context.wanted
        let (followed, hybrid) = context.artists(for: parts.subs)
        var stationDraw = SeededRandom(seed: parts.seed)
        let stationArtists = context.stationArtists(for: parts.stationSubs ?? parts.subs, local: parts.localCharts, world: parts.charts,
                                                    using: &stationDraw)

        var again = music.sections.first { HomeContentRules.isListenAgain($0) }
        let againItems = (again?.items ?? []).filter(wanted)
        again?.items = againItems

        // YouTube Music's rows, cleaned up.
        var ytRows: [Shelf] = music.sections.compactMap { s -> Shelf? in
            if HomeContentRules.isListenAgain(s) || HomeContentRules.isCommunity(s) { return nil }
            var s = s
            s.items = s.items.filter(wanted)
            // "Kitaplığınızdan": playlists and albums, not artists.
            if HomeContentRules.titled(s, .library) {
                s.items = s.items.filter { $0.kind == .playlist || $0.kind == .album }
            }
            return s.items.isEmpty ? nil : s
        }
        // Its personal mixes (Beğendiğim müzikler, Tekrar Mix'i, Karışık Keşif…) move up.
        let ytMixes = ytRows.flatMap(\.items).filter { HomeContentRules.isPersonalMix($0) }
        ytRows = ytRows.compactMap { s -> Shelf? in
            var s = s
            s.items.removeAll { HomeContentRules.isPersonalMix($0) }
            return s.items.isEmpty ? nil : s
        }
        let quick = (ytRows.firstIndex { HomeContentRules.titled($0, .quickPicks) }
            // Named otherwise there: the first list of songs is the quick picks.
            ?? (M.language == .tr || M.language == .en ? nil : ytRows.firstIndex { $0.layout == .list && $0.hasTracks })).map { ytRows.remove(at: $0) }
        // Thin rows are left out (their "more" pages are often about something else).
        ytRows = ytRows.compactMap { s -> Shelf? in
            let least = s.hasTracks && s.layout == .list ? Self.minimumSongs : Self.minimumCards
            return (s.layout == .nav || s.items.count >= least) ? s : nil
        }

        let quickItems = quick?.items ?? []
        let recentSongs = HomeMedia.recent(parts.history).filter(wanted)
        var mixArtist: [String: String] = [:]
        let topMixes = context.topArtists
            .sorted { profile.listened($0.name) > profile.listened($1.name) }
            .map { a -> MediaItem in
                let m = HomeMedia.mix(name: a.name, seed: a.seed)
                if let id = HomeMedia.artistId(a.name, in: a.seed) { mixArtist[m.title] = id }
                return m
            }

        let trend = (parts.charts?.sections ?? []).filter(\.hasTracks).flatMap(\.items).filter(wanted)
        let trendSongs = trend.filter { $0.kind == .song } + trend.filter { $0.kind != .song && $0.isTrack }

        // Mixes around the artists of your quick picks, one per artist.
        var mixTitles = Set(topMixes.map(\.title))
        var seedMixes: [MediaItem] = []
        for it in quickItems + recentSongs + trendSongs where seedMixes.count < 16 {
            guard let vid = it.videoId else { continue }
            let name = it.artists.first?.name ?? it.subtitle.components(separatedBy: " • ").first ?? ""
            guard !name.isEmpty, mixTitles.insert("\(name) Mix").inserted else { continue }
            seedMixes.append(HomeMedia.mix(name: name, videoId: vid, cover: it.thumbnail))
            if let id = it.artists.first?.id, id.hasPrefix("UC") { mixArtist["\(name) Mix"] = id }
        }

        let editorial = HomeContentRules.editorialPool(music, extra: parts.editorial, wanted: wanted)
        return Basis(context: context, followed: followed, hybrid: hybrid, stationArtists: stationArtists, ytRows: ytRows, ytMixes: ytMixes,
                     quick: quick, recentSongs: recentSongs, again: again, topMixes: topMixes, seedMixes: seedMixes,
                     mixArtist: mixArtist, trendSongs: trendSongs, editorial: editorial)
    }

    /// The page from what `parts` holds; rows without enough in them are left out (nil:
    /// nothing to show).
    static func assemble(_ parts: HomeParts, using b: Basis) -> BrowsePage? {
        let profile = b.context.profile, wanted = b.context.wanted, photos = parts.photos

        var used = Set<String>()
        func take(_ items: [MediaItem], limit: Int) -> [MediaItem] {
            var out: [MediaItem] = []
            for item in items where out.count < limit {
                if used.insert(item.recommendationKey).inserted { out.append(item) }
            }
            return out
        }
        func shelf(_ id: String, _ title: String, _ subtitle: String?, _ items: [MediaItem],
                   limit: Int, minimum: Int = HomeAssembly.minimumCards, layout: ShelfLayout = .cards,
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
        let artistPages = artists.prefix(2).map { a in a.browseId.flatMap { parts.artistPages[$0] } ?? empty }
        // Stations on the artist's profile photo (YouTube Music's own picture of an artist is
        // often a crop of their banner); without one, the picture they have.
        let stations = b.stationArtists.map { a -> MediaItem in
            var station = HomeMedia.station(a)
            if let id = a.browseId, let photo = photos[id] { station.thumbnail = photo }
            return station
        }

        // Related sets need no name matching. The first step has neither feed nor search.
        let candidates = parts.sets.searched + (parts.feed?.items ?? [])
        var videos = parts.sets.related
        if !candidates.isEmpty {
            let genres = b.context.genres(for: parts.playlists)
            let names = HomeSetRanking.listenedNames(b.context.setArtists, b.followed, quickItems + recentSongs)
                .union(genres.map { QueueCurator.normalize($0) })
            videos += candidates.filter { HomeSetRanking.mentions($0, names) }
        }
        let sets = HomeSetRanking.rank(videos.filter {
            !$0.mix && $0.seconds >= QueueCurator.setSeconds && wanted($0.item)
        }, profile).map(\.item)

        var page: [Shelf] = []

        // 1. Tiles: shortcuts, so what they show may appear again below.
        var tilePool: [MediaItem] = Array(b.ytMixes.prefix(4))
        tilePool.append(contentsOf: topMixes.prefix(2))
        tilePool.append(contentsOf: recentSongs)
        tilePool.append(contentsOf: b.ytMixes.dropFirst(4))
        tilePool.append(contentsOf: seedMixes)
        tilePool.append(contentsOf: quickItems)
        let tiles = HomeMixing.unique(tilePool, limit: 8)
        if tiles.count >= 4 {
            page.append(Shelf(id: "home-tiles", title: Self.greeting(), strapline: nil, layout: .shortcuts,
                              items: tiles, more: nil, continuation: nil, top: nil))
        }

        // 2. One pick at a time + stations, right under the tiles. The picks as decided
        // (HomePicks.candidates). Keep showcase picks independent of `used` so notifications,
        // new releases and popular playlists below aren't thinned out.
        let picks = HomeMixing.unique(parts.picks ?? [], limit: HomePicks.limit)
        if !picks.isEmpty || stations.count >= fewestStations {
            page.append(Shelf(id: "home-picks", title: M.t("Tavsiye edilen istasyonlar", "Recommended stations"),
                              strapline: nil, layout: .picks,
                              items: picks + (stations.count >= fewestStations ? stations : []), more: nil, continuation: nil, top: nil,
                              pending: parts.picks == nil ? true : nil))
        }

        // Notifications: under the picks, newest first.
        if let s = shelf("notifications", M.t("Senin için bildirimler", "Notifications for you"), nil, parts.noteItems, limit: 20, minimum: 2) { page.append(s) }
        // 3.
        if let s = shelf("recent", M.t("Son çalınanlar", "Recently played"), nil, recentSongs, limit: 20) { page.append(s) }
        // 4. Quick picks: a random mix, every source represented, two songs per artist at most.
        let favourites = b.context.quickFavourites
        var quickDraw = SeededRandom(seed: parts.seed &+ 1)
        let picksList = HomeMixing.randomMix([
            (quickItems, 6), (parts.savedSongs, 6), (recentSongs, 4), (b.trendSongs, 4), (favourites, 4),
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
        if let s = shelf("editorial", M.t("YouTube Music'ten popüler listeler", "Popular playlists from YouTube Music"), nil, b.editorial, limit: 30) { page.append(s) }
        // 9.
        if artists.count > 1, artistPages.count > 1,
           let s = Self.similarShelf(artists[1], artistPages[1].sections, wanted, shelf) { page.append(s) }
        // 10.–12.
        // Shown exactly as on the "Yeni Çıkanlar" page (not thinned against the other rows).
        if !parts.followedNew.isEmpty {
            page.append(Shelf(id: "home-releases", title: M.t("Yeni çıkanlar", "New releases"), strapline: nil, layout: .cards,
                              items: parts.followedNew, more: nil, continuation: nil, top: nil))
        }
        if let s = shelf("sets", M.t("Uzun setler", "Long sets"), nil, sets, limit: 30) { page.append(s) }
        if let s = shelf("artists", M.t("Favori sanatçıların", "Your favourite artists"), nil, b.followed, limit: 30) { page.append(s) }
        // 13. As YouTube Music gives it (not thinned against the other rows).
        if let again = b.again, again.items.count >= fewestAgain {
            page.append(Shelf(id: "home-again", title: M.t("Tekrar dinle", "Listen again"), strapline: nil,
                              layout: again.layout, items: again.items, more: nil, continuation: nil, top: nil))
        }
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

    /// Other artists the artist's fans listen to (never the artist's own releases).
    private static func similarShelf(_ artist: MediaItem, _ sections: [Shelf], _ wanted: (MediaItem) -> Bool,
                                     _ shelf: (String, String, String?, [MediaItem], Int, Int, ShelfLayout, MediaItem?) -> Shelf?) -> Shelf? {
        let own = ListeningProfile.key(artist.title)
        let items = HomeContentRules.similarParts(sections, wanted).artists.filter {
            $0.browseId != artist.browseId && ListeningProfile.key($0.title) != own
        }
        return shelf("similar-\(artist.recommendationKey)", M.t("\(artist.title) ile benzer diğer müzikler", "More like \(artist.title)"), nil,
                     items, 24, minimumCards, .similar, artist)
    }

    // MARK: - Page bits

    /// "Günaydın", "İyi günler"… as Spotify greets by the time of day.
    private static func greeting(_ date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return M.t("Günaydın", "Good morning")
        case 12..<18: return M.t("İyi günler", "Good afternoon")
        case 18..<23: return M.t("İyi akşamlar", "Good evening")
        default: return M.t("İyi geceler", "Good night")
        }
    }
}
