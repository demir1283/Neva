import Foundation

/// The "Yeni Çıkanlar" page: what's new from your artists, what's popular here and
/// worldwide, then YouTube Music's new releases.
///
/// 1. Dinlediğin sanatçılardan: the latest releases of the artists you follow (`followed`,
///    also the home page's "Yeni çıkanlar" row) with, in between, this year's releases of
///    artists you listen to on YouTube Music (`FEmusic_history`, then those of your liked
///    songs; twenty artists, two releases each).
/// 2. "<country> listelerinde": YouTube Music's charts where you are, deduplicated and
///    without old releases.
/// 3. Dünyada popüler: international new releases (`FEmusic_new_releases` via `browseIn`)
///    interleaved with worldwide charts, prioritizing artists from your YouTube Music
///    subscriptions and listening history.
/// 4. Yeni albümler ve single'lar: YouTube Music's new releases (full "more" list),
///    prioritizing your YouTube Music artists while preserving YouTube Music's order.
/// 5. Yeni müzik videoları: local and international new music videos.
///
/// The home page's filters apply (what you said not to recommend, unwanted songs,
/// community playlists, releases from before last year). Each release or song shows once
/// on the page, in the highest row it fits: once per artist and normalized title (for
/// albums, singles, songs and videos alike, editions counting as the same release). In
/// each row no two items side by side share an artist; charts and new releases take at
/// most two per artist.
@MainActor
enum NewReleases {
    // MARK: The followed artists' releases (shared with the home page)

    private static let followedKey = "home|new-followed-2"

    /// The latest 20 releases of the artists you follow. First what they put out this month
    /// (their uploads in YouTube's subscriptions feed, shown as the single or album), then
    /// this year's releases from their pages (last year's too only in January and February:
    /// HomeContentRules.isRecent; twenty artists at most: those with an upload this month, then
    /// the ones you listen to most), newest year first, the artists in turns. Kept 15 minutes, so the home page and this page show the same.
    ///
    /// Made once at a time: the home page and the bell ask at the same moment when the app
    /// opens, and the second waits for the first's twenty artist pages (`running`) instead
    /// of fetching them again. Each caller then applies its own `wanted`.
    static func followed(_ engine: YTMusic, epoch: Int, subs: [MediaItem], uploads: [YouTubeVideo],
                         profile: ListeningProfile, wanted: @escaping (MediaItem) -> Bool) async -> [MediaItem] {
        guard epoch == engine.accountEpoch else { return [] }
        let cache = PageCache.shared
        if cache.isFresh(followedKey), let kept = cache.value(followedKey, as: [MediaItem].self) {
            return kept.filter(wanted)
        }
        let made = (try? await running.value(for: followedKey) {
            guard epoch == engine.accountEpoch else { return [] }
            return await lookUpFollowed(engine, epoch: epoch, subs: subs, uploads: uploads, profile: profile)
        }) ?? []
        return made.filter(wanted)
    }

    /// `followed`'s list being made now.
    private static let running = SharedReads<String, [MediaItem]>()

    /// Another account: what was being made for the last one is dropped (YTMusic.boot).
    static func reset() {
        running.cancelAll()
    }

    private static func lookUpFollowed(_ engine: YTMusic, epoch: Int, subs: [MediaItem], uploads: [YouTubeVideo],
                                       profile: ListeningProfile) async -> [MediaItem] {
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
        let ids = HomeMixing.unique(monthUploads.map(\.0) + byListening, limit: 20).compactMap(\.browseId)
        let pages = await HomeSources.pages(engine, ids.map { ($0, String?.none) })
        let pageById = Dictionary(zip(ids, pages), uniquingKeysWith: { a, _ in a })
        let year = Calendar.current.component(.year, from: Date())
        // Always build the shared cache entry unfiltered so one caller's `wanted`
        // cannot hide releases from another caller; `followed` filters on return.
        func releases(of id: String) -> [MediaItem] {
            guard let p = pageById[id] else { return [] }
            return releasesOnPage(p, id: id, name: byId[id]?.title ?? "", sinceYear: year - 1, wanted: { _ in true })
        }

        var list: [MediaItem] = []
        for (artist, video) in monthUploads {
            guard let id = artist.browseId,
                  let r = releases(of: id).first(where: { HomeContentRules.isRecent($0) && HomeContentRules.sameTitle($0.title, video.item.title) })
            else { continue }
            list.append(r)
        }
        let perArtist = ids.map { releases(of: $0) }
        // Last year's releases aren't new any more after February.
        let years = Calendar.current.component(.month, from: Date()) <= 2 ? [year, year - 1] : [year]
        for y in years {
            let lists = perArtist.map { $0.filter { HomeContentRules.year($0) == y } }
            for round in 0..<(lists.map(\.count).max() ?? 0) {
                for l in lists where round < l.count { list.append(l[round]) }
            }
        }
        let out = HomeMixing.unique(list, limit: 20)
        // Not when dropped (another account): its pages may be missing, and it was theirs.
        guard epoch == engine.accountEpoch else { return [] }
        if !out.isEmpty, !Task.isCancelled { cache.store(out, for: followedKey, lifetime: PageCache.Lifetime.page) }
        return out
    }

    /// An artist page's albums and singles since `sinceYear`, newest year first (in page
    /// order within a year), with the artist's name on them.
    private static func releasesOnPage(_ page: BrowsePage, id: String, name: String, sinceYear: Int,
                                       wanted: (MediaItem) -> Bool) -> [MediaItem] {
        let artist = page.header?.title ?? name
        return HomeContentRules.similarParts(page.sections, wanted).releases
            .filter { (HomeContentRules.year($0) ?? 0) >= sinceYear }
            .enumerated()
            .sorted { (HomeContentRules.year($0.element) ?? 0, -$0.offset) > (HomeContentRules.year($1.element) ?? 0, -$1.offset) }
            .map { $0.element.by(artist, id: id) }
    }

    // MARK: Variety, deduplication & account-based ranking (this page)

    /// Bracketed words that only name an edition of a release ("Deluxe Edition",
    /// "Extended", "Remastered", "10th Anniversary"): the same release. Other music keeps
    /// its brackets ("Extended Mix", "Remix", "Live").
    nonisolated static let editionWords: Set<String> = [
        "deluxe", "edition", "expanded", "extended", "remaster", "remastered", "anniversary",
        "bonus", "track", "tracks", "version", "special", "complete", "collector", "collectors",
        "s", "the", "th", "st", "nd", "rd",
    ]

    /// Compiled once for edition-bracket stripping in `releaseKey`.
    nonisolated private static let bracketRegex = try! NSRegularExpression(pattern: #"\s*[\(\[]([^\)\]]*)[\)\]]"#)

    /// Per-build / per-call temporary memo so repeated passes (`prioritize`, `selectSection`,
    /// `spread`) reuse normalized artist keys without a global unbounded cache.
    nonisolated struct KeyMemo {
        private struct ArtistInput: Hashable {
            let names: [String]
            let subtitle: String
        }
        private var artistKeysByInput: [ArtistInput: [String]] = [:]

        mutating func artistKeys(for item: MediaItem) -> [String] {
            let names = item.artists.map(\.name)
            let input = ArtistInput(names: names, subtitle: names.isEmpty ? item.subtitle : "")
            if let kept = artistKeysByInput[input] { return kept }
            let computed = NewReleases.artistKeys(item)
            artistKeysByInput[input] = computed
            return computed
        }
    }

    /// A release's artists, as names: its credits, or else the subtitle's names (without
    /// "Single", "Albüm" and the year).
    nonisolated static func artistKeys(_ item: MediaItem) -> [String] {
        var names = item.artists.map(\.name)
        if names.isEmpty {
            let kinds = Set(YTWords.words(.releaseKinds))
            let durationTokens: Set<String> = ["dk", "sn", "sa", "min", "mins", "sec", "secs", "hr", "hrs"]
            func isDurationText(_ s: String) -> Bool {
                let words = s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                return !words.isEmpty && words.contains(where: { $0.allSatisfy(\.isNumber) })
                    && words.allSatisfy { $0.allSatisfy(\.isNumber) || durationTokens.contains($0) }
            }
            names = item.subtitle.components(separatedBy: " • ")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter {
                    !kinds.contains($0.lowercased())
                        && !PlayCount.isCount($0)
                        && !isDurationText($0)
                        && $0.rangeOfCharacter(from: .letters) != nil
                }
            for separator in [", "] + YTWords.words(.and) {
                names = names.flatMap { $0.components(separatedBy: separator) }
            }
        }
        var seen = Set<String>()
        return names.map { QueueCurator.normalize($0) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The same for one release in all its editions: its first artist and its title without
    /// edition words.
    nonisolated static func releaseKey(_ item: MediaItem) -> String {
        releaseKey(item, artistKeys: artistKeys(item))
    }

    nonisolated private static func releaseKey(_ item: MediaItem, artistKeys: [String]) -> String {
        var title = item.title
        if title.contains("(") || title.contains("[") {
            let ns = title as NSString
            let matches = bracketRegex.matches(in: title, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var keep = ""
                var last = 0
                for m in matches {
                    let words = ns.substring(with: m.range(at: 1)).lowercased()
                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                    let edition = !words.isEmpty && words.allSatisfy { editionWords.contains($0) || $0.contains(where: \.isNumber) }
                    keep += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    if !edition { keep += ns.substring(with: m.range) }
                    last = m.range.location + m.range.length
                }
                title = keep + ns.substring(from: last)
            }
        }
        let core = QueueCurator.normalize(QueueCurator.stripDecorations(title))
        return (artistKeys.first ?? "") + "|" + core
    }

    /// Deduplication key for any release, song, or music video when both artist and title
    /// are present; nil when either side is empty so unrelated unlabeled items never collide.
    nonisolated static func dedupeKey(_ item: MediaItem) -> String? {
        dedupeKey(item, artistKeys: artistKeys(item))
    }

    nonisolated private static func dedupeKey(_ item: MediaItem, artistKeys: [String]) -> String? {
        let key = releaseKey(item, artistKeys: artistKeys)
        let parts = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return key
    }

    /// Minimum number of items required for a New Releases shelf to be shown.
    nonisolated static let minSectionItems = 4

    /// Selects up to `limit` items for one shelf in a single pass:
    /// - rejects duplicates against previously visible shelves (`used`, `usedReleases`) and
    ///   this shelf's tentative picks;
    /// - enforces `perArtist` (when set) across all artists of a joint release without
    ///   spending quota or keys on rejected candidates;
    /// - applies `spread` so adjacent items don't share an artist when avoidable;
    /// - commits keys to `used` / `usedReleases` only when the shelf reaches `minItems`.
    nonisolated static func selectSection(_ items: [MediaItem], limit: Int, perArtist: Int? = nil,
                                          minItems: Int = minSectionItems,
                                          used: inout Set<String>, usedReleases: inout Set<String>) -> [MediaItem] {
        var memo = KeyMemo()
        return selectSection(items, limit: limit, perArtist: perArtist, minItems: minItems,
                             used: &used, usedReleases: &usedReleases, memo: &memo)
    }

    nonisolated static func selectSection(_ items: [MediaItem], limit: Int, perArtist: Int? = nil,
                                          minItems: Int = minSectionItems,
                                          used: inout Set<String>, usedReleases: inout Set<String>,
                                          memo: inout KeyMemo) -> [MediaItem] {
        var rowUsed = Set<String>()
        var rowReleases = Set<String>()
        var artistCounts: [String: Int] = [:]
        var accepted: [MediaItem] = []
        for it in items where accepted.count < limit {
            let recKey = it.recommendationKey
            if used.contains(recKey) || rowUsed.contains(recKey) { continue }
            let keys = memo.artistKeys(for: it)
            let relKey = dedupeKey(it, artistKeys: keys)
            if let relKey, usedReleases.contains(relKey) || rowReleases.contains(relKey) { continue }
            if let perArtist {
                guard keys.allSatisfy({ artistCounts[$0, default: 0] < perArtist }) else { continue }
                for k in keys { artistCounts[k, default: 0] += 1 }
            }
            rowUsed.insert(recKey)
            if let relKey { rowReleases.insert(relKey) }
            accepted.append(it)
        }
        guard accepted.count >= minItems else { return [] }
        used.formUnion(rowUsed)
        usedReleases.formUnion(rowReleases)
        return spread(accepted, memo: &memo)
    }

    /// Deduplicates items against `used` (recommendationKey) and `usedReleases` (artist +
    /// normalized title across albums, songs, and videos), then spreads adjacent artists.
    nonisolated static func deduplicate(_ items: [MediaItem], limit: Int,
                                        used: inout Set<String>, usedReleases: inout Set<String>) -> [MediaItem] {
        selectSection(items, limit: limit, perArtist: nil, minItems: 0, used: &used, usedReleases: &usedReleases)
    }

    /// Extracts unique artists with YouTube channel IDs (`UC…`) from YouTube Music's own
    /// listening history (`FEmusic_history`), ordered by recency/appearance.
    nonisolated static func historyArtists(from page: BrowsePage?, excluding: Set<String>,
                                           limit: Int) -> [(id: String, name: String)] {
        guard let page else { return [] }
        var seen = excluding
        var out: [(id: String, name: String)] = []
        for item in page.sections.flatMap(\.items) {
            for artist in item.artists where artist.id.hasPrefix("UC") && !artist.name.isEmpty {
                guard seen.insert(artist.id).inserted else { continue }
                out.append((artist.id, artist.name))
                if out.count == limit { return out }
            }
        }
        return out
    }

    /// Stably promotes items matching the listener's YouTube Music artists (subscriptions
    /// and YouTube Music listening history), then by how much the account likes them
    /// (YTMusic.taste), keeping original YouTube Music order within each tier.
    nonisolated static func prioritize(_ items: [MediaItem], preferredArtists: Set<String>,
                                       affinity: (String) -> Double = { _ in 0 }) -> [MediaItem] {
        var memo = KeyMemo()
        return prioritize(items, preferredArtists: preferredArtists, affinity: affinity, memo: &memo)
    }

    nonisolated static func prioritize(_ items: [MediaItem], preferredArtists: Set<String>,
                                       affinity: (String) -> Double = { _ in 0 },
                                       memo: inout KeyMemo) -> [MediaItem] {
        var matched: [(item: MediaItem, score: Double, index: Int)] = []
        var rest: [MediaItem] = []
        for (i, item) in items.enumerated() {
            let keys = memo.artistKeys(for: item)
            let isAccountMatch = !preferredArtists.isEmpty && keys.contains { preferredArtists.contains($0) }
            let localScore = keys.map(affinity).max() ?? 0
            if isAccountMatch || localScore >= 1.0 {
                let score = (isAccountMatch ? 10.0 : 0.0) + min(localScore, 5.0)
                matched.append((item, score, i))
            } else {
                rest.append(item)
            }
        }
        guard !matched.isEmpty else { return items }
        matched.sort { ($0.score, -$0.index) > ($1.score, -$1.index) }
        return matched.map(\.item) + rest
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
        var memo = KeyMemo()
        return spread(items, memo: &memo)
    }

    nonisolated static func spread(_ items: [MediaItem], memo: inout KeyMemo) -> [MediaItem] {
        var pool = items.map { ($0, Set(memo.artistKeys(for: $0))) }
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
        return (HomeMixing.unique(all + shown, limit: 400), true)
    }

    /// International region for global new releases (US for non-US listeners, GB for US).
    private static var internationalRegion: String {
        Locale.current.region?.identifier.uppercased() == "US" ? "GB" : "US"
    }

    static func build(_ engine: YTMusic, hidden: Set<String>) async throws -> BrowsePage {
        let account = engine.accountTask
        let epoch = engine.accountEpoch
        let intlRegion = Self.internationalRegion
        async let profileTask = engine.taste()
        async let ytHistoryTask = Self.logged("YT Music geçmişi") { try await engine.page(for: .history) }
        async let localTask = try? engine.browse("FEmusic_new_releases", params: nil)
        async let intlTask = Self.logged("uluslararası yeni çıkanlar") {
            try await engine.browse("FEmusic_new_releases", params: nil, region: intlRegion)
        }
        async let localChartsTask = Self.logged("yerel liste") { try await engine.browse("FEmusic_charts", params: nil) }
        async let globalChartsTask = Self.logged("dünya listesi") { try await engine.globalCharts() }
        async let subsTask = try? engine.subscribedArtists()
        async let uploadsTask = try? engine.youtubeSubscriptions()
        let profile = await profileTask
        guard epoch == engine.accountEpoch else { throw CancellationError() }
        let subs = await subsTask ?? []
        let uploads = (await uploadsTask)?.items ?? []
        let ytHistory = await ytHistoryTask

        let wanted = HomeContentRules.wanted(hidden: hidden, profile: profile)

        // Preferred artist keys from YouTube Music's own account data (subscriptions +
        // YT Music listening history).
        var preferredArtists = Set(subs.map { QueueCurator.normalize($0.title) }.filter { !$0.isEmpty })
        for item in (ytHistory?.sections ?? []).flatMap(\.items) {
            for key in Self.artistKeys(item) { preferredArtists.insert(key) }
        }

        // 1a. The artists you follow (with uploads from the last 31 days first).
        let followedNew = await followed(engine, epoch: epoch, subs: subs, uploads: uploads,
                                         profile: profile, wanted: wanted)

        guard epoch == engine.accountEpoch else { throw CancellationError() }
        // 1b. Artists listened to on YouTube Music (`FEmusic_history`, with channel IDs
        // directly from YT Music) that you don't follow; the liked songs' artists fill the
        // remaining slots up to 20.
        let followedIds = Set(subs.compactMap(\.browseId))
        let fromYTHistory = Self.historyArtists(from: ytHistory, excluding: followedIds, limit: 20)
        var heardIds = fromYTHistory.map(\.id)
        var heardNames = Dictionary(uniqueKeysWithValues: fromYTHistory)
        if heardIds.count < 20 {
            let liked = try await profile.rankedArtists(limitPerList: 30)
            guard account.isCurrent, epoch == engine.accountEpoch else { throw CancellationError() }
            for a in liked {
                guard let id = a.id, id.hasPrefix("UC"), !followedIds.contains(id), !heardIds.contains(id) else { continue }
                heardIds.append(id)
                heardNames[id] = a.name
                if heardIds.count == 20 { break }
            }
        }
        let heardPages = await HomeSources.pages(engine, heardIds.map { ($0, String?.none) })
        let year = Calendar.current.component(.year, from: Date())
        let perArtist = zip(heardIds, heardPages).map { id, page -> [MediaItem] in
            var releases = Set<String>()
            return Array(releasesOnPage(page, id: id, name: heardNames[id] ?? "", sinceYear: year - 1, wanted: wanted)
                .filter { HomeContentRules.isRecent($0) && releases.insert(Self.releaseKey($0)).inserted }
                .prefix(2))
        }
        var heardNew: [MediaItem] = []
        for round in 0..<2 {
            for list in perArtist where round < list.count { heardNew.append(list[round]) }
        }

        // Each release or song once across visible shelves (albums, singles, songs and
        // videos alike by artist + normalized title), no artist twice side by side in a row.
        var used = Set<String>()
        var usedReleases = Set<String>()
        var keyMemo = KeyMemo()

        // Keep fresh monthly uploads at the very front, then interleave followed & heard.
        let recentUploadTitles = uploads
            .filter { !$0.mix && ($0.ageDays ?? 99) <= 31 && $0.seconds >= 60 && $0.seconds < QueueCurator.setSeconds }
            .map { $0.item.title }
        let monthlyFirst = followedNew.filter { r in recentUploadTitles.contains { HomeContentRules.sameTitle(r.title, $0) } }
        let followedRest = followedNew.filter { r in !monthlyFirst.contains { $0.recommendationKey == r.recommendationKey } }
        let rowYours = Self.selectSection(monthlyFirst + HomeMixing.interleave(followedRest, heardNew),
                                          limit: 40, used: &used, usedReleases: &usedReleases, memo: &keyMemo)

        // 2. What is popular here now: local YouTube Music charts, without old catalog hits.
        let (localCharts, globalCharts, localPage, intlPage) = await (localChartsTask, globalChartsTask, localTask, intlTask)
        async let hereTask = Self.chartTracks(engine, localCharts, label: "yerel liste")
        async let worldChartTask = Self.chartTracks(engine, globalCharts, label: "dünya listesi")
        async let localAlbumsTask = allNewAlbums(engine, localPage, region: nil)
        async let intlAlbumsTask = allNewAlbums(engine, intlPage, region: intlRegion)

        let hereTracks = (await hereTask).filter { wanted($0) && !HomeContentRules.isOld($0) }
        let rowHere = Self.selectSection(hereTracks, limit: 40, perArtist: 2, used: &used, usedReleases: &usedReleases, memo: &keyMemo)

        // 3. Worldwide new & popular: international new releases (fresh, current year)
        // interleaved with deduplicated worldwide charts, prioritized by YT Music account taste.
        let intlAll = await intlAlbumsTask
        let intlNew = intlAll.items.filter {
            wanted($0) && !HomeContentRules.isOld($0) && (HomeContentRules.year($0) == nil || HomeContentRules.isRecent($0))
        }
        let worldTracks = (await worldChartTask).filter { wanted($0) && !HomeContentRules.isOld($0) }
        let worldPool = Self.prioritize(HomeMixing.interleave(intlNew, worldTracks),
                                        preferredArtists: preferredArtists,
                                        affinity: { profile.affinity($0) },
                                        memo: &keyMemo)
        let rowWorld = Self.selectSection(worldPool, limit: 40, perArtist: 2, used: &used, usedReleases: &usedReleases, memo: &keyMemo)

        // 4. YouTube Music's new albums and singles (full list), prioritized by YT Music
        // account artists (subscriptions + YT Music history) before general releases.
        guard localPage != nil || intlPage != nil || !rowYours.isEmpty || !rowHere.isEmpty || !rowWorld.isEmpty else {
            throw URLError(.cannotLoadFromNetwork)
        }
        let localAll = await localAlbumsTask
        let newAlbums = localAll.items.filter {
            wanted($0) && !HomeContentRules.isOld($0) && (HomeContentRules.year($0) == nil || HomeContentRules.isRecent($0))
        }
        let rankedNewAlbums = Self.prioritize(newAlbums,
                                              preferredArtists: preferredArtists,
                                              affinity: { profile.affinity($0) },
                                              memo: &keyMemo)
        let rowNew = Self.selectSection(rankedNewAlbums, limit: 40, perArtist: 2, used: &used, usedReleases: &usedReleases, memo: &keyMemo)

        // 5. New music videos: followed channels' recent music videos first, then
        // prioritized local + international new music videos and chart videos, strictly
        // capped at one video per channel/artist so no single channel dominates the shelf.
        let subIds = Set(subs.compactMap(\.browseId))
        let subKeys = Set(subs.map { ListeningProfile.key($0.title) })
        let followedVideos = uploads.compactMap { v -> MediaItem? in
            guard !v.mix, let age = v.ageDays, age <= 31, v.seconds >= 90, v.seconds < QueueCurator.setSeconds else { return nil }
            let isFollowed = (v.channelId.map { subIds.contains($0) } ?? false) || subKeys.contains(ListeningProfile.key(v.channel))
            guard isFollowed, wanted(v.item) else { return nil }
            return v.item.asWide
        }
        let localVideos = (localPage?.sections ?? []).flatMap(\.items)
            .filter { $0.isTrack && $0.kind != .song && wanted($0) && !HomeContentRules.isOld($0) }
            .map(\.asWide)
        let intlVideos = (intlPage?.sections ?? []).flatMap(\.items)
            .filter { $0.isTrack && $0.kind != .song && wanted($0) && !HomeContentRules.isOld($0) }
            .map(\.asWide)
        let chartVideos = HomeMixing.interleave(
            hereTracks.filter { $0.kind != .song }.map(\.asWide),
            worldTracks.filter { $0.kind != .song }.map(\.asWide)
        )
        let discoverVideos = Self.prioritize(
            HomeMixing.interleave(HomeMixing.interleave(localVideos, intlVideos), chartVideos),
            preferredArtists: preferredArtists,
            affinity: { profile.affinity($0) },
            memo: &keyMemo
        )
        let rowVideos = Self.selectSection(followedVideos + discoverVideos, limit: 30, perArtist: 1,
                                           used: &used, usedReleases: &usedReleases, memo: &keyMemo)

        // Diagnostic: how many each row had to choose from, and how many it shows.
        EngineLog.write("Yeni Çıkanlar: senin sanatçıların \(followedNew.count)+\(heardNew.count) (YT geçmişi \(fromYTHistory.count)) → \(rowYours.count) | "
            + "burada popüler \(hereTracks.count) → \(rowHere.count) | "
            + "dünyada yeni/popüler \(intlNew.count)+\(worldTracks.count) → \(rowWorld.count) | "
            + "yeni albüm ve single \(newAlbums.count)\(localAll.full ? " (tam liste)" : "") → \(rowNew.count) | "
            + "video \(followedVideos.count)+\(localVideos.count)+\(intlVideos.count)+\(chartVideos.count) → \(rowVideos.count)")

        let rows: [(String, String, [MediaItem])] = [
            ("yours", M.t("Dinlediğin sanatçılardan", "From artists you listen to"), rowYours),
            ("here", Self.hereTitle, rowHere),
            ("world", M.t("Dünyada popüler", "Popular worldwide"), rowWorld),
            ("albums", M.t("Yeni albümler ve single'lar", "New albums and singles"), rowNew),
            ("videos", M.t("Yeni müzik videoları", "New music videos"), rowVideos),
        ]
        let sections = rows.filter { $0.2.count >= Self.minSectionItems }.map { id, title, items in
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
              let name = M.language.locale.localizedString(forRegionCode: code) else {
            return M.t("Bulunduğun yerde popüler", "Popular where you are")
        }
        return M.t("\(name) listelerinde", "Popular in \(name)")
    }
}
