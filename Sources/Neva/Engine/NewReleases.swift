import Foundation

/// The "Yeni Çıkanlar" page: what's new from your artists, what's popular here and
/// worldwide, then YouTube Music's new releases.
///
/// 1. Dinlediğin sanatçılardan: the latest releases of the artists you follow (`followed`,
///    also the home page's "Yeni çıkanlar" row) with, in between, this year's releases of
///    artists you listen to in the app but don't follow (from the listening history, the
///    latest heard first; twenty artists, two releases each; artist pages give the year only).
/// 2. "<country> listelerinde": YouTube Music's charts where you are, in their order.
/// 3. Dünyada popüler: its worldwide charts.
/// 4. Yeni albümler ve single'lar: YouTube Music's new releases, the whole list behind its
///    page's "more", in its order.
/// 5. Yeni müzik videoları.
///
/// The home page's filters apply (what you said not to recommend, unwanted songs,
/// community playlists, releases from before last year). Each release shows once on the
/// page, in the highest row it fits: once per artist and title, editions ("Deluxe
/// Edition", "Extended", "Remastered") counting as the same release. In each row no two
/// items side by side share an artist; the charts and new releases take at most two per
/// artist.
@MainActor
enum NewReleases {
    // MARK: The followed artists' releases (shared with the home page)

    private static let followedKey = "home|new-followed-2"

    /// The latest 20 releases of the artists you follow. First what they put out this month
    /// (their uploads in YouTube's subscriptions feed, shown as the single or album), then
    /// this year's releases from their pages (last year's too only in January and February:
    /// PersonalHome.isRecent; twenty artists at most: those with an upload this month, then
    /// the ones you listen to most), newest year first, the artists in turns. Kept 15 minutes, so the home page and this page show the same.
    ///
    /// Made once at a time: the home page and the bell ask at the same moment when the app
    /// opens, and the second waits for the first's twenty artist pages (`running`) instead
    /// of fetching them again. Each caller then applies its own `wanted`.
    static func followed(_ engine: YTMusic, subs: [MediaItem], uploads: [YouTubeVideo],
                         profile: ListeningProfile, wanted: @escaping (MediaItem) -> Bool) async -> [MediaItem] {
        let cache = PageCache.shared
        if cache.isFresh(followedKey), let kept = cache.value(followedKey, as: [MediaItem].self) {
            return kept.filter(wanted)
        }
        let made = await running.run(followedKey) {
            await lookUpFollowed(engine, subs: subs, uploads: uploads, profile: profile, wanted: wanted)
        }
        return made.filter(wanted)
    }

    /// `followed`'s list being made now.
    private static let running = InFlight<[MediaItem]>()

    /// Another account: what was being made for the last one is dropped (YTMusic.boot).
    static func reset() {
        running.cancelAll()
    }

    private static func lookUpFollowed(_ engine: YTMusic, subs: [MediaItem], uploads: [YouTubeVideo],
                                       profile: ListeningProfile, wanted: @escaping (MediaItem) -> Bool) async -> [MediaItem] {
        let cache = PageCache.shared
        let byId = Dictionary(subs.compactMap { a in a.browseId.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
        let byKey = Dictionary(subs.map { (ListeningProfile.key($0.title), $0) }, uniquingKeysWith: { a, _ in a })
        // Uploads of the last month (songs and clips, not sets), newest first.
        let monthUploads: [(MediaItem, YouTubeVideo)] = uploads.compactMap { v in
            guard !v.mix, let age = v.ageDays, age <= 31, v.seconds >= 60, v.seconds < QueueCurator.setSeconds else { return nil }
            let match = v.channelId.flatMap { byId[$0] } ?? byKey[ListeningProfile.key(v.channel)]
            return match.map { ($0, v) }
        }
        let byListening = subs.enumerated()
            .map { ($0.element, profile.listened($0.element.title) - Double($0.offset) * 0.001) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        let ids = PersonalHome.unique(monthUploads.map(\.0) + byListening, limit: 20).compactMap(\.browseId)
        let pages = await PersonalHome.pages(engine, ids.map { ($0, String?.none) })
        let pageById = Dictionary(zip(ids, pages), uniquingKeysWith: { a, _ in a })
        let year = Calendar.current.component(.year, from: Date())
        func releases(of id: String) -> [MediaItem] {
            guard let p = pageById[id] else { return [] }
            return releasesOnPage(p, id: id, name: byId[id]?.title ?? "", sinceYear: year - 1, wanted: wanted)
        }

        var list: [MediaItem] = []
        for (artist, video) in monthUploads {
            guard let id = artist.browseId,
                  let r = releases(of: id).first(where: { PersonalHome.isRecent($0) && PersonalHome.sameTitle($0.title, video.item.title) })
            else { continue }
            list.append(r)
        }
        let perArtist = ids.map { releases(of: $0) }
        // Last year's releases aren't new any more after February.
        let years = Calendar.current.component(.month, from: Date()) <= 2 ? [year, year - 1] : [year]
        for y in years {
            let lists = perArtist.map { $0.filter { PersonalHome.year($0) == y } }
            for round in 0..<(lists.map(\.count).max() ?? 0) {
                for l in lists where round < l.count { list.append(l[round]) }
            }
        }
        let out = PersonalHome.unique(list, limit: 20)
        // Not when dropped (another account): its pages may be missing, and it was theirs.
        if !out.isEmpty, !Task.isCancelled { cache.store(out, for: followedKey, lifetime: PageCache.Lifetime.page) }
        return out
    }

    /// An artist page's albums and singles since `sinceYear`, newest year first (in page
    /// order within a year), with the artist's name on them.
    private static func releasesOnPage(_ page: BrowsePage, id: String, name: String, sinceYear: Int,
                                       wanted: (MediaItem) -> Bool) -> [MediaItem] {
        let artist = page.header?.title ?? name
        return PersonalHome.similarParts(page.sections, wanted).releases
            .filter { (PersonalHome.year($0) ?? 0) >= sinceYear }
            .enumerated()
            .sorted { (PersonalHome.year($0.element) ?? 0, -$0.offset) > (PersonalHome.year($1.element) ?? 0, -$1.offset) }
            .map { $0.element.by(artist, id: id) }
    }

    // MARK: Variety (this page)

    /// Bracketed words that only name an edition of a release ("Deluxe Edition",
    /// "Extended", "Remastered", "10th Anniversary"): the same release. Other music keeps
    /// its brackets ("Extended Mix", "Remix", "Live").
    nonisolated static let editionWords: Set<String> = [
        "deluxe", "edition", "expanded", "extended", "remaster", "remastered", "anniversary",
        "bonus", "track", "tracks", "version", "special", "complete", "collector", "collectors",
        "s", "the", "th", "st", "nd", "rd",
    ]

    /// A release's artists, as names: its credits, or else the subtitle's names (without
    /// "Single", "Albüm" and the year).
    nonisolated static func artistKeys(_ item: MediaItem) -> [String] {
        var names = item.artists.map(\.name)
        if names.isEmpty {
            let kinds: Set<String> = ["single", "album", "albüm", "ep", "video", "song", "şarkı"]
            names = item.subtitle.components(separatedBy: " • ")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !kinds.contains($0.lowercased()) && $0.rangeOfCharacter(from: .letters) != nil }
                .flatMap { $0.components(separatedBy: ", ") }
                .flatMap { $0.components(separatedBy: " & ") }
                .flatMap { $0.components(separatedBy: " ve ") }
                .flatMap { $0.components(separatedBy: " and ") }
        }
        var seen = Set<String>()
        return names.map { QueueCurator.normalize($0) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The same for one release in all its editions: its first artist and its title without
    /// edition words.
    nonisolated static func releaseKey(_ item: MediaItem) -> String {
        var title = item.title
        if let re = try? NSRegularExpression(pattern: #"\s*[\(\[]([^\)\]]*)[\)\]]"#) {
            let ns = title as NSString
            var keep = ""
            var last = 0
            for m in re.matches(in: title, range: NSRange(location: 0, length: ns.length)) {
                let words = ns.substring(with: m.range(at: 1)).lowercased()
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                let edition = !words.isEmpty && words.allSatisfy { editionWords.contains($0) || $0.contains(where: \.isNumber) }
                keep += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                if !edition { keep += ns.substring(with: m.range) }
                last = m.range.location + m.range.length
            }
            title = keep + ns.substring(from: last)
        }
        let core = QueueCurator.normalize(QueueCurator.stripDecorations(title))
        return (artistKeys(item).first ?? "") + "|" + core
    }

    /// At most `perArtist` items of any artist (an item with several artists counts for
    /// each), in the order given.
    nonisolated static func capped(_ items: [MediaItem], perArtist: Int) -> [MediaItem] {
        var counts: [String: Int] = [:]
        return items.filter { it in
            let keys = artistKeys(it)
            guard keys.allSatisfy({ counts[$0, default: 0] < perArtist }) else { return false }
            for k in keys { counts[k, default: 0] += 1 }
            return true
        }
    }

    /// The same order, except that an item sharing an artist with the one before it waits
    /// for the next one that doesn't (when none is left, it comes anyway).
    nonisolated static func spread(_ items: [MediaItem]) -> [MediaItem] {
        var pool = items.map { ($0, Set(artistKeys($0))) }
        var out: [MediaItem] = []
        var last = Set<String>()
        while !pool.isEmpty {
            let i = pool.firstIndex { $0.1.isDisjoint(with: last) } ?? 0
            let (item, keys) = pool.remove(at: i)
            out.append(item)
            last = keys
        }
        return out
    }

    // MARK: The page

    /// YouTube Music's new albums and singles. Its page shows the first couple of dozen;
    /// the whole list is behind the shelf's "more" ("Tümünü gör"): read from there (with
    /// what the page shows), or else just what the page shows.
    private static func allNewAlbums(_ engine: YTMusic, _ page: BrowsePage?,
                                     region: String?) async -> (items: [MediaItem], full: Bool) {
        guard let page else { return ([], false) }
        let shown = page.sections.flatMap(\.items).filter { $0.kind == .album }
        guard let shelf = page.sections.first(where: { s in s.more?.browseId != nil && s.items.contains { $0.kind == .album } }),
              let more = shelf.more, let id = more.browseId else { return (shown, false) }
        let full: BrowsePage
        do { full = try await engine.browse(id, params: more.params, region: region) }
        catch {
            EngineLog.write("Yeni çıkanların tam listesi alınamadı (\(region ?? "yerel")): \(error.localizedDescription)")
            return (shown, false)
        }
        let all = full.sections.flatMap(\.items).filter { $0.kind == .album }
        guard all.count > shown.count else { return (shown, false) }
        return (PersonalHome.unique(all + shown, limit: 400), true)
    }

    static func build(_ engine: YTMusic, hidden: Set<String>) async throws -> BrowsePage {
        async let profileTask = ListeningProfile.load()
        async let localTask = try? engine.browse("FEmusic_new_releases", params: nil)
        async let localChartsTask = Self.logged("yerel liste") { try await engine.browse("FEmusic_charts", params: nil) }
        async let globalChartsTask = Self.logged("dünya listesi") { try await engine.globalCharts() }
        async let subsTask = try? engine.subscribedArtists()
        async let uploadsTask = try? engine.youtubeSubscriptions()
        let profile = await profileTask
        let subs = await subsTask ?? []

        func wanted(_ i: MediaItem) -> Bool {
            !hidden.contains(i.recommendationKey) && !profile.isUnwanted(i.videoId) && !PersonalHome.isCommunityList(i)
        }

        // 1a. The artists you follow.
        let followedNew = await followed(engine, subs: subs, uploads: (await uploadsTask)?.items ?? [],
                                         profile: profile, wanted: wanted)

        // 1b. Artists heard in the app (recently or for long) that you don't follow: up to
        // two releases of this year each, the artists in turns.
        let followedIds = Set(subs.compactMap(\.browseId))
        var heardIds: [String] = []
        var heardNames: [String: String] = [:]
        for a in profile.recentArtists(limit: 30) + profile.topListened(limit: 30) {
            guard let id = a.id, id.hasPrefix("UC"), !followedIds.contains(id), !heardIds.contains(id) else { continue }
            heardIds.append(id)
            heardNames[id] = a.name
            if heardIds.count == 20 { break }
        }
        let heardPages = await PersonalHome.pages(engine, heardIds.map { ($0, String?.none) })
        let year = Calendar.current.component(.year, from: Date())
        let perArtist = zip(heardIds, heardPages).map { id, page -> [MediaItem] in
            var releases = Set<String>()
            return Array(releasesOnPage(page, id: id, name: heardNames[id] ?? "", sinceYear: year - 1, wanted: wanted)
                .filter { PersonalHome.isRecent($0) && releases.insert(Self.releaseKey($0)).inserted }
                .prefix(2))
        }
        var heardNew: [MediaItem] = []
        for round in 0..<2 {
            for list in perArtist where round < list.count { heardNew.append(list[round]) }
        }

        // Each release once on the page (an album or single also by artist and title, so
        // an edition of it counts as the same), no artist twice side by side in a row.
        var used = Set<String>()
        var usedReleases = Set<String>()
        func fresh(_ items: [MediaItem], limit: Int) -> [MediaItem] {
            var out: [MediaItem] = []
            for it in items where out.count < limit {
                let release = it.kind == .album ? Self.releaseKey(it) : nil
                if used.contains(it.recommendationKey) { continue }
                if let release, usedReleases.contains(release) { continue }
                used.insert(it.recommendationKey)
                if let release { usedReleases.insert(release) }
                out.append(it)
            }
            return Self.spread(out)
        }
        // The followed artists' releases first, the heard ones' in between.
        let rowYours = fresh(PersonalHome.interleave(followedNew, heardNew), limit: 40)

        // 2, 3. What is popular here and worldwide now: YouTube Music's charts, in their order.
        let (localCharts, globalCharts) = await (localChartsTask, globalChartsTask)
        async let hereTask = Self.chartTracks(engine, localCharts, label: "yerel liste")
        async let worldTask = Self.chartTracks(engine, globalCharts, label: "dünya listesi")
        let hereTracks = (await hereTask).filter(wanted)
        let worldTracks = (await worldTask).filter(wanted)
        let rowHere = fresh(Self.capped(hereTracks, perArtist: 2), limit: 40)
        let rowWorld = fresh(Self.capped(worldTracks, perArtist: 2), limit: 40)

        // 4. YouTube Music's new albums and singles (the whole list, in its order).
        let localPage = await localTask
        guard localPage != nil || !rowYours.isEmpty || !rowHere.isEmpty || !rowWorld.isEmpty else {
            throw URLError(.cannotLoadFromNetwork)
        }
        let localAll = await allNewAlbums(engine, localPage, region: nil)
        // Last year's are left out too (after February), when the year shows.
        let newAlbums = localAll.items.filter {
            wanted($0) && !PersonalHome.isOld($0) && (PersonalHome.year($0) == nil || PersonalHome.isRecent($0))
        }
        let rowNew = fresh(Self.capped(newAlbums, perArtist: 2), limit: 40)

        // 5. New music videos.
        let videos = (localPage?.sections ?? []).flatMap(\.items)
            .filter { $0.isTrack && $0.kind != .song && wanted($0) }
            .map(\.asWide)
        let rowVideos = fresh(videos, limit: 30)

        // Diagnostic: how many each row had to choose from, and how many it shows.
        EngineLog.write("Yeni Çıkanlar: senin sanatçıların \(followedNew.count)+\(heardNew.count) → \(rowYours.count) | "
            + "burada popüler \(hereTracks.count) → \(rowHere.count) | "
            + "dünyada popüler \(worldTracks.count) → \(rowWorld.count) | "
            + "yeni albüm ve single \(newAlbums.count)\(localAll.full ? " (tam liste)" : "") → \(rowNew.count) | "
            + "video \(videos.count) → \(rowVideos.count)")

        let rows: [(String, String, [MediaItem])] = [
            ("yours", M.t("Dinlediğin sanatçılardan", "From artists you listen to"), rowYours),
            ("here", Self.hereTitle, rowHere),
            ("world", M.t("Dünyada popüler", "Popular worldwide"), rowWorld),
            ("albums", M.t("Yeni albümler ve single'lar", "New albums and singles"), rowNew),
            ("videos", M.t("Yeni müzik videoları", "New music videos"), rowVideos),
        ]
        let sections = rows.filter { $0.2.count >= 4 }.map { id, title, items in
            Shelf(id: "new-\(id)", title: title, strapline: nil, layout: .cards, items: items,
                  more: nil, continuation: nil, top: nil)
        }
        return BrowsePage(header: nil, chips: [], sections: sections, continuation: nil)
    }

    /// A page, or nil with the reason in the log.
    private static func logged(_ label: String, _ load: () async throws -> BrowsePage) async -> BrowsePage? {
        do { return try await load() }
        catch {
            EngineLog.write("Yeni Çıkanlar: \(label) alınamadı — \(error.localizedDescription)")
            return nil
        }
    }

    /// A chart page's songs and videos, songs first, in chart order. When the page lists
    /// its charts as playlists instead ("Top 100 songs", "Top 100 music videos"), the
    /// first two of those are opened and taken in turns. What the page held goes to the log.
    private static func chartTracks(_ engine: YTMusic, _ page: BrowsePage?, label: String) async -> [MediaItem] {
        guard let page else { return [] }
        let shape = page.sections.map { s in
            "\(s.title) \(s.items.count) [\(Set(s.items.map(\.kind.rawValue)).sorted().joined(separator: ","))]"
        }.joined(separator: "; ")
        EngineLog.write("Yeni Çıkanlar: \(label) bölümleri: \(shape.isEmpty ? "yok" : shape)")
        let tracks = page.sections.filter(\.hasTracks).flatMap(\.items).filter(\.isTrack)
        if !tracks.isEmpty {
            return tracks.filter { $0.kind == .song } + tracks.filter { $0.kind != .song }
        }
        let lists = Array(page.sections.flatMap(\.items)
            // Not the Shorts chart: songs as heard under Shorts, not as music people play.
            .filter { $0.kind == .playlist && $0.browseId != nil && !$0.title.localizedCaseInsensitiveContains("shorts") }
            .prefix(2))
        var opened: [[MediaItem]] = []
        for list in lists {
            guard let id = list.browseId else { continue }
            do {
                let p = try await engine.browse(id, params: list.params)
                opened.append(p.sections.flatMap(\.items).filter(\.isTrack))
            } catch {
                EngineLog.write("Yeni Çıkanlar: \(label) listesi açılamadı (\(list.title)) — \(error.localizedDescription)")
            }
        }
        EngineLog.write("Yeni Çıkanlar: \(label) çalma listelerinden: \(lists.map(\.title)) → \(opened.map(\.count))")
        var out: [MediaItem] = []
        for i in 0..<(opened.map(\.count).max() ?? 0) {
            for l in opened where i < l.count { out.append(l[i]) }
        }
        return out
    }

    /// "Türkiye listelerinde" / "Popular in Türkiye", by the Mac's region.
    private static var hereTitle: String {
        guard let code = Locale.current.region?.identifier,
              let name = Locale(identifier: M.turkish ? "tr_TR" : "en_US").localizedString(forRegionCode: code) else {
            return M.t("Bulunduğun yerde popüler", "Popular where you are")
        }
        return M.t("\(name) listelerinde", "Popular in \(name)")
    }
}
