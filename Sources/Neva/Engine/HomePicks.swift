import Foundation

/// "Senin için seçildi": which picks, and the wide picture of each one's artist.
@MainActor
enum HomePicks {
    /// How many picks the showcase has.
    nonisolated static let limit = 20

    /// The last whole set made in this session (in memory): fills the showcase when a source
    /// doesn't answer.
    private static var last: (session: Int, picks: [MediaItem]) = (0, [])

    static func keep(_ picks: [MediaItem], session: Int) { last = (session, picks) }

    /// `picks`, with others (what showed before, then the last set) up to the full number.
    static func filled(_ picks: [MediaItem], with others: [MediaItem] = [], session: Int,
                       wanted: (MediaItem) -> Bool) -> [MediaItem] {
        guard picks.count < limit else { return picks }
        let kept = last.session == session ? last.picks : []
        return HomeMixing.unique(picks + (others + kept).filter(wanted), limit: limit)
    }

    enum Photo: Equatable {
        case found(String)
        /// None of its artists has one.
        case none
        /// YouTube didn't answer: worth asking again.
        case failed
    }

    /// The wide picture of a pick's artist, from their YouTube Music page. A playlist names
    /// no artist: those of its first songs, up to three. A video names the YouTube channel
    /// that put it up, often not the artist's page on YouTube Music: then the artist of the
    /// same name is searched for. Never a profile picture.
    static func photo(of pick: MediaItem, _ engine: any HomePageSource) async -> Photo {
        var ids = pick.artists.map(\.id).filter { $0.hasPrefix("UC") }
        if ids.isEmpty, let b = pick.browseId ?? pick.playlistId {
            // A playlist's page is its "VL" id ("RDCLAK…" alone isn't a page).
            let id = b.hasPrefix("RD") || b.hasPrefix("PL") ? "VL" + b : b
            guard let page = try? await engine.page(for: BrowseTarget(browseId: id, params: nil, kind: .playlist, title: nil),
                                                    force: false) else { return .failed }
            for track in page.sections.flatMap(\.items) where track.isTrack && ids.count < 3 {
                for a in track.artists where a.id.hasPrefix("UC") && !ids.contains(a.id) { ids.append(a.id) }
            }
        }
        var failed = false
        for id in ids.prefix(3) {
            guard !Task.isCancelled else { return .failed }
            guard let page = try? await engine.page(for: BrowseTarget(browseId: id, params: nil, kind: .artist, title: nil),
                                                    force: false) else { failed = true; continue }
            if let url = banner(of: page) { return .found(url) }
        }
        if pick.kind != .playlist, let name = pick.artists.first?.name, !name.isEmpty, !Task.isCancelled {
            guard let results = try? await engine.search(name, params: nil) else { return .failed }
            if let id = artist(named: name, in: results), !ids.contains(id) {
                guard let page = try? await engine.page(for: BrowseTarget(browseId: id, params: nil, kind: .artist, title: nil),
                                                        force: false) else { return .failed }
                if let url = banner(of: page) { return .found(url) }
            }
        }
        return failed ? .failed : .none
    }

    /// The page of the artist called exactly `name` (as ListeningProfile.key compares names).
    private static func artist(named name: String, in results: BrowsePage) -> String? {
        let key = ListeningProfile.key(name)
        guard !key.isEmpty else { return nil }
        let found: [MediaItem] = results.sections.compactMap(\.top) + results.sections.flatMap(\.items)
        return found.first { $0.isArtist && ($0.browseId ?? "").hasPrefix("UC") && ListeningProfile.key($0.title) == key }?.browseId
    }

    /// The showcase's picks when others come while it is on screen: the one shown and the
    /// next stay where they are, the rest are the new ones. So nothing changes in view.
    nonisolated static func turned(_ shown: [MediaItem], at index: Int, to picks: [MediaItem],
                                   without hidden: Set<String>) -> [MediaItem] {
        guard !shown.isEmpty, !picks.isEmpty else { return picks }
        let at = index % shown.count
        var keys = Set<String>()
        var line: [MediaItem] = []
        for pick in [shown[at], shown[(at + 1) % shown.count]] + picks where line.count < picks.count && !hidden.hides(pick) {
            if keys.insert(pick.recommendationKey).inserted { line.append(pick) }
        }
        guard !line.isEmpty else { return picks }
        // Laid from the shown one's place on, round to the start.
        let start = min(at, line.count - 1)
        return line.indices.map { line[($0 - start + line.count) % line.count] }
    }

    /// The wide picture at the top of an artist's page, in the showcase's shape (the data
    /// script asks for its pictures square); nil when the page has none.
    nonisolated static func banner(of page: BrowsePage) -> String? {
        guard page.header?.style == .artist, page.header?.portrait != true, let url = page.header?.thumbnail, !url.isEmpty else { return nil }
        return url.replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w1280-h720", options: .regularExpression)
    }

    /// `page` with the picks in the place kept for them; nil when it kept none.
    static func placed(_ picks: [MediaItem], in page: BrowsePage) -> BrowsePage? {
        guard let at = page.sections.firstIndex(where: { $0.layout == .picks && $0.pending == true }) else { return nil }
        var page = page
        page.sections[at].items = HomeMixing.unique(picks, limit: limit) + page.sections[at].items
        page.sections[at].pending = nil
        return page
    }

    /// The followed channels' uploads, without those that are a release's own video: the
    /// release is among the picks itself.
    static func clips(_ videos: [MediaItem], besides releases: [MediaItem]) -> [MediaItem] {
        videos.filter { v in
            guard let channel = v.artists.first?.id else { return true }
            return !releases.contains { r in
                r.artists.contains { $0.id == channel } && HomeContentRules.sameTitle(r.title, v.title)
            }
        }
    }

    /// Blended showcase picks (~20 cards): notification videos, new singles/albums (from
    /// followed artists and new releases), and local + global trending playlists.
    static func candidates(music: BrowsePage, editorial: [MediaItem], releases: BrowsePage?,
                           followedNew: [MediaItem] = [], notifications: [MediaItem] = [],
                           charts: BrowsePage? = nil, subs: [MediaItem],
                           context: HomeRecommendations, limit: Int = HomePicks.limit) -> [MediaItem] {
        let wanted = context.wanted
        let followed = Set(subs.filter(wanted).map { ListeningProfile.key($0.title) })

        // 1. New singles & albums: followed artists' newest releases first, then scored releases.
        let followedAlbums = followedNew.filter {
            ($0.kind == .album || $0.kind == .song) && wanted($0) && !HomeContentRules.isOld($0)
        }
        let generalAlbums = (releases?.sections ?? []).flatMap(\.items)
            .filter { $0.kind == .album && wanted($0) && !HomeContentRules.isOld($0) }
            .enumerated()
            .map { (i, item) -> (MediaItem, Double) in
                (item, Self.releaseScore(item, context.profile, followed) - Double(i) * 0.001)
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
        let albums = HomeMixing.unique(followedAlbums + generalAlbums, limit: limit)

        // 2. Video uploads from notifications (bell / Inbox).
        let videos = HomeMixing.unique(notifications.filter {
            ($0.kind == .video || $0.wide) && wanted($0)
        }, limit: limit)

        // 3. Local & global trending/editorial playlists first; music-home playlists only as fallback.
        let chartLists = (charts?.sections ?? []).flatMap(\.items)
            .filter { $0.kind == .playlist && wanted($0) }
        let trending = HomeMixing.interleave(editorial.filter(wanted), chartLists)
        let homeFallback = music.sections.flatMap(\.items).filter { HomeContentRules.isOfficial($0) && wanted($0) }
        let lists = HomeMixing.unique(trending + homeFallback, limit: limit)

        // Round-robin blend across the three sources so the showcase stays varied and
        // still reaches `limit` (~20) even if one source returns few or no items.
        let buckets = [albums, videos, lists].filter { !$0.isEmpty }
        var blended: [MediaItem] = []
        let maxCount = buckets.map(\.count).max() ?? 0
        for i in 0..<maxCount {
            for bucket in buckets where i < bucket.count {
                blended.append(bucket[i])
            }
        }
        return HomeMixing.unique(blended, limit: limit)
    }

    /// How much a release is "yours": artists you listen to, and artists you follow.
    private static func releaseScore(_ item: MediaItem, _ profile: ListeningProfile, _ keys: Set<String>) -> Double {
        var names = item.artists.map(\.name)
        if names.isEmpty {
            names = item.subtitle.components(separatedBy: " • ").first?
                .components(separatedBy: CharacterSet(charactersIn: ",&")) ?? []
        }
        return names.map { name -> Double in
            let n = name.trimmingCharacters(in: .whitespaces)
            return profile.affinity(n) + (keys.contains(ListeningProfile.key(n)) ? 1 : 0)
        }.max() ?? 0
    }
}
