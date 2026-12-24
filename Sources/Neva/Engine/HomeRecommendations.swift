import Foundation

/// Only bounded results cross back to the main actor. Keep the two listening
/// limits separate because topListened applies its limit before compactMap.
private struct HomeRankings: Sendable {
    let recentArtists: [ListeningProfile.HeardArtist]
    let topListened: [ListeningProfile.HeardArtist]
    let setArtists: [ListeningProfile.HeardArtist]
    let topArtists: [(name: String, seed: ListeningProfile.Track)]
    let favourites, allTime: [ListeningProfile.Track]
    let setSeeds: [String]

    nonisolated init(_ profile: ListeningProfile) async throws {
        try Task.checkCancellation()
        recentArtists = profile.recentArtists(limit: 15)
        try Task.checkCancellation()
        topListened = profile.topListened(limit: 15)
        try Task.checkCancellation()
        setArtists = profile.topListened(limit: 60)
        try Task.checkCancellation()
        topArtists = profile.topArtists(limit: 12)
        try Task.checkCancellation()
        favourites = profile.favourites(limit: 40)
        try Task.checkCancellation()
        allTime = profile.allTime(limit: 30)
        try Task.checkCancellation()
        setSeeds = profile.setSeeds(limit: 3).map(\.videoId)
    }
}

/// One instance per home build. Only the complete library is used for set queries.
@MainActor
final class HomeRecommendations {
    let profile: ListeningProfile
    let wanted: @Sendable (MediaItem) -> Bool
    private let rankings: HomeRankings
    var topArtists: [(name: String, seed: ListeningProfile.Track)] { rankings.topArtists }
    var favourites: [ListeningProfile.Track] { rankings.favourites }
    var setArtists: [ListeningProfile.HeardArtist] { rankings.setArtists }
    var setSeeds: [String] { rankings.setSeeds }
    lazy var quickFavourites = (rankings.allTime + favourites.prefix(30))
        .map { HomeMedia.item($0) }.filter(wanted)

    typealias Artists = (followed: [MediaItem], hybrid: [MediaItem])
    private var artistResult: (subs: [MediaItem], artists: Artists)?

    func artists(for subs: [MediaItem]) -> Artists {
        if let artistResult, artistResult.subs == subs { return artistResult.artists }
        let artists = buildArtists(subs)
        artistResult = (subs, artists)
        return artists
    }

    private var genreResult: (titles: [String], genres: [String])?

    init(profile: ListeningProfile, hidden: Set<String>) async throws {
        rankings = try await HomeRankings(profile)
        try Task.checkCancellation()
        self.profile = profile
        wanted = HomeContentRules.wanted(hidden: hidden, profile: profile)
    }

    func prepareGenres(for playlists: [MediaItem]) async throws -> [String] {
        let titles = playlists.map(\.title)
        if let genreResult, genreResult.titles == titles { return genreResult.genres }
        let genres = try await HomeSetRanking.scanGenres(profile, titles: titles)
        genreResult = (titles, genres)
        return genres
    }

    func genres(for playlists: [MediaItem]) -> [String] {
        let titles = playlists.map(\.title)
        if let genreResult, genreResult.titles == titles { return genreResult.genres }
        let genres = HomeSetRanking.topGenres(profile, playlists: titles, limit: 3)
        genreResult = (titles, genres)
        return genres
    }

    /// The artists you follow (Favori sanatçıların), the ones you listen to most first; and a
    /// hybrid of the 15 heard or followed most recently and the 15 listened to longest
    /// (stations, cards).
    private func buildArtists(_ subs: [MediaItem]) -> Artists {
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
        let recentArtists = HomeMixing.unique(HomeMixing.interleave(rankings.recentArtists.compactMap(artistItem),
                                                                    Array(subs.prefix(15))), limit: 15)
        let topArtists = HomeMixing.unique(rankings.topListened.compactMap(artistItem) + followed, limit: 15)
        let hybrid = HomeMixing.unique(HomeMixing.interleave(topArtists, recentArtists), limit: 30).filter { wanted($0) && $0.browseId != nil }
        return (followed, hybrid)
    }

    /// How many stations the home page recommends.
    static let stationCount = 15

    /// Whether the charts' artists are needed among the stations: with no subscriptions, or
    /// too few of them for a row.
    func needsChartStations(_ subs: [MediaItem]) -> Bool { stationPool(subs).count < HomeAssembly.fewestStations }

    /// The recommended stations: artists and channels you're subscribed to, picked at random
    /// (`rng`: anew each time the page is built). Without subscriptions (or with too few for
    /// a row), artists of the local and the worldwide charts, in turn.
    func stationArtists(for subs: [MediaItem], local: BrowsePage? = nil, world: BrowsePage? = nil,
                        using rng: inout SeededRandom) -> [MediaItem] {
        let own = Array(stationPool(subs).shuffled(using: &rng).prefix(Self.stationCount))
        guard own.count < HomeAssembly.fewestStations else { return own }
        let here = chartArtists(local).shuffled(using: &rng)
        let everywhere = chartArtists(world).shuffled(using: &rng)
        return HomeMixing.unique(own + HomeMixing.interleave(here, everywhere), limit: Self.stationCount)
    }

    private func stationPool(_ subs: [MediaItem]) -> [MediaItem] {
        HomeMixing.unique(subs.filter { wanted($0) && $0.browseId?.isEmpty == false }, limit: subs.count)
    }

    /// The artists a chart lists, or else its songs' artists.
    private func chartArtists(_ page: BrowsePage?) -> [MediaItem] {
        let items = (page?.sections ?? []).flatMap(\.items)
        let listed = items.filter { $0.kind == .artist && $0.browseId?.hasPrefix("UC") == true }
        let ofSongs = items.filter(\.isTrack).compactMap(\.artists.first).filter { $0.id.hasPrefix("UC") }.map { a in
            MediaItem(uid: "artist-\(a.id)", kind: .artist, title: a.name, subtitle: "", thumbnail: nil,
                      videoId: nil, browseId: a.id, params: nil, playlistId: nil, artists: [], album: nil,
                      duration: nil, explicit: false, play: nil, wide: false, color: nil)
        }
        return HomeMixing.unique((listed + ofSongs).filter(wanted), limit: 40)
    }

    /// Who to search sets for: the most listened artists, or the first ones you follow.
    func setSearchArtists(_ followed: [MediaItem]) -> [String] {
        var names = topArtists.prefix(3).map { $0.name }
        for a in followed where names.count < 3 && !names.contains(a.title) { names.append(a.title) }
        return names
    }
}
