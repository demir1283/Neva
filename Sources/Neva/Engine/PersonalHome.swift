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
///  3. Son çalınanlar: YouTube Music's own history, whatever device it was played on.
///  4. Hızlı seçimler: a fresh random mix each visit of YouTube Music's picks, songs from
///     your saved playlists, what you played lately, worldwide hits and old favourites.
///  5. "<Ad> için derlendi": YouTube Music's personal mixes and artist mixes.
///  6. "<Sanatçı> ile benzer diğer müzikler": the artists its fans also listen to.
///  7. En çok dinlediğin mix'ler.
///  8. YouTube Music'ten popüler listeler: editorial playlists, local and worldwide in turn.
///  9. A second "benzer diğer müzikler" row.
/// 10. Yeni çıkanlar: the latest 20 releases of the artists you follow, the same list as on
///     the "Yeni Çıkanlar" page (NewReleases.followed).
/// 11. Uzun setler: sets in the kinds of music you listen to most (found from the titles of
///     your playlists and of the sets you played), and sets of your artists.
/// 12. Favori sanatçıların: the artists you follow.
/// 13. Tekrar dinle: YouTube Music's own "Yeniden dinleyin", then its remaining rows.
///
/// Left out everywhere: community playlists, songs the history says you
/// don't want, and whatever you said not to recommend. The page is built from scratch each
/// time it is built, in steps (`build`'s `onPartial`): first from the account's YouTube Music
/// home and what the Mac has (listening history, followed artists, library), then with the
/// secondary rows, then with the bell's notifications and the long sets. HomeView keeps the
/// whole page in memory (PageCache) and decides when it is built again.
@MainActor
enum PersonalHome {
    private struct LoadError: LocalizedError {
        var errorDescription: String? { M.t("Ana sayfa yüklenemedi.", "The home page couldn't be loaded.") }
    }

    /// Builds the page in steps. `onPartial` gets it first as soon as the account's YouTube
    /// Music home has come (with the listening history, the followed artists, what the
    /// library has read so far; "Senin için seçildi" has its place kept until its whole set
    /// is chosen, and comes next), then again when the secondary rows (new releases, editors'
    /// lists, artist pages, pictures) are in; what is returned has everything, the bell's
    /// notifications and the long sets too. The secondary sources start at once
    /// but wait behind the first ones at YouTube (RequestGate's normal line).
    static func build(_ engine: YTMusic, hidden: Set<String>,
                      onPartial: (@MainActor (BrowsePage) -> Void)? = nil) async throws -> BrowsePage {
        try await HomeBuildTasks.run { jobs in
            try await build(engine, hidden: hidden, onPartial: onPartial, jobs: jobs)
        }
    }

    /// How long the showcase waits for its sources on opening, from the start (seconds).
    private static let picksDeadline: Double = 9

    private static func build(_ engine: YTMusic, hidden: Set<String>,
                              onPartial: (@MainActor (BrowsePage) -> Void)?, jobs: HomeBuildTasks) async throws -> BrowsePage {
        let clock = ContinuousClock()
        let started = clock.now
        let epoch = engine.accountEpoch
        let session = engine.sessionID
        func check() throws {
            try Task.checkCancellation()
            guard session == engine.sessionID, epoch == engine.accountEpoch else { throw CancellationError() }
        }
        try check()
        // What the account likes, from YouTube Music's history and liked songs.
        let profileTask = jobs.start { @MainActor in await engine.taste() }
        async let musicTask = try? engine.home(params: nil)
        // The artists you follow: the library's list (subscribedArtists waits for all of
        // it). The first step doesn't wait for it: it uses what the library has read by
        // then (on a cold start, nothing: the listening history's artists alone).
        let subsTask = jobs.start { @MainActor in (try? await engine.subscribedArtists()) ?? [] }
        // What was played lately, on any device ("Son çalınanlar", the tiles).
        let historyTask = jobs.start { @MainActor in
            try? await engine.page(for: .history)
        }
        async let feedTask = secondary { try? await engine.youtubeHome() }
        let releasesTask = jobs.start { @MainActor in try? await engine.browse("FEmusic_new_releases", params: nil) }
        let chartsTask = jobs.start { @MainActor in await secondary { try? await engine.globalCharts() } }
        // YouTube's subscriptions feed (the notifications row, and the new releases).
        let uploadsTask = jobs.start { @MainActor in await secondary { try? await engine.youtubeSubscriptions() } }
        // The bell's list, made alongside the rest (the bell waits for this one, not another).
        async let bellTask = secondary { await Inbox.shared.latest() }
        let editorialTask = jobs.start { @MainActor in await secondary { await HomeSources.editorialPlaylists(engine) } }
        // The library's first pages (YTMusic.boot no longer waits for them).
        async let libraryTask: Void = engine.libraryReady()
        let profile = await profileTask.value(within: 4) ?? ListeningProfile(plays: [], ratings: [], now: Date())
        try check()
        let subsNow = engine.library.artists
        let context = try await HomeRecommendations(profile: profile, hidden: hidden)
        try check()
        let wanted = context.wanted
        let seed = UInt64.random(in: 0 ... .max)

        // The artists you follow, for the first step: all of them if they come in time, else
        // what the library has read by then.
        let firstSubsTask = jobs.start { @MainActor in await subsTask.value(within: 1.5) ?? engine.library.artists }
        // The stations' square pictures (their avatar on YouTube, not their page's banner);
        // the other artists' come with the second step. Kept while the app runs;
        // `channelPhotos` is a background command (RequestGate), and the home page doesn't
        // wait to ask again for the few YouTube turns away.
        let stationsTask = jobs.start { @MainActor () -> [String: String] in
            var draw = SeededRandom(seed: seed)
            let firstSubs = await firstSubsTask.value
            let ids = context.stationArtists(for: firstSubs, using: &draw).compactMap(\.browseId)
            guard !ids.isEmpty, !Task.isCancelled else { return [:] }
            return await RequestGate.Priority.$forced.withValue(.high) { await engine.channelPhotos(ids, retry: false) }
        }

        // Phase 1: what came first, shown at once.
        let result = await musicTask
        try check()
        guard let music = result else { throw LoadError() }
        var parts = HomeParts(music: music, subs: subsNow,
                              ownerName: HomeAssembly.ownerName(engine.account?.name),
                              seed: seed, playlists: engine.library.playlists)
        // "Yeni çıkanlar": the latest releases of the artists you follow, the very list the
        // "Yeni Çıkanlar" page shows first (NewReleases.followed: shared with the bell's,
        // which asks at the same moment, and kept 15 minutes). For the row and the picks.
        let followedNewTask = jobs.start { @MainActor in
            let subs = await subsTask.value, uploads = await uploadsTask.value
            return await secondary {
                await NewReleases.followed(engine, epoch: epoch, subs: subs, uploads: uploads?.items ?? [], profile: profile, wanted: wanted)
            }
        }
        let videosTask = jobs.start { @MainActor in await Inbox.videos(engine, profile: profile).filter(wanted) }
        // The picks: made one way only, from all of their sources (the followed artists' new
        // releases, their channels' videos, the lists played most now), on opening as on a
        // refresh. The set the showcase opens with stays (below): it isn't swapped for another
        // while it is looked at, so it isn't shown before it is the whole one. A source that
        // takes longer than `picksDeadline` is left out. The showcase looks for the artists'
        // pictures itself, card by card.
        @MainActor func pick(within limit: Double?) async -> [MediaItem] {
            func ready<T: Sendable>(_ task: Task<T, Never>) async -> T? {
                guard let limit else { return await task.value }
                let spent = started.duration(to: clock.now) / .seconds(1)
                return await task.value(within: max(0.05, limit - spent))
            }
            let subs = await ready(subsTask) ?? engine.library.artists
            let releases = await ready(releasesTask).flatMap { $0 }
            let videos = await ready(videosTask)
            let editorial = await ready(editorialTask)
            let charts = await ready(chartsTask).flatMap { $0 }
            let followedNew = await ready(followedNewTask)
            guard !Task.isCancelled, session == engine.sessionID, epoch == engine.accountEpoch else { return [] }
            let clips = HomePicks.clips(videos ?? [], besides: followedNew ?? [])
            func count(_ n: Int?) -> String { n.map(String.init) ?? "yetişmedi" }
            EngineLog.write("Vitrin kaynakları: takip edilenlerden yeni \(count(followedNew?.count)), video \(count(videos.map { _ in clips.count })), "
                            + "liste \(count(editorial?.count)), dünya listesi \(charts == nil ? "yok" : "var"), yeni çıkanlar \(releases == nil ? "yok" : "var"), "
                            + "\(EngineLog.ms(since: started))")
            return HomePicks.candidates(music: music, editorial: editorial ?? [], releases: releases,
                                        followedNew: followedNew ?? [], notifications: clips,
                                        charts: charts, subs: subs, context: context)
        }
        let picksTask = onPartial == nil ? nil : jobs.start { @MainActor in
            HomePicks.filled(await pick(within: Self.picksDeadline), session: session, wanted: wanted)
        }
        // A refresh over existing content publishes only the final page.
        var firstPage: BrowsePage?
        if let onPartial {
            if let ready = await stationsTask.value(within: 2.5) { parts.photos.merge(ready) { a, _ in a } }
            // Already there when the sources are kept from before.
            parts.picks = await picksTask?.value(within: 0.3)
            parts.subs = await firstSubsTask.value
            // The stations stay the ones it opens with, too.
            if !context.needsChartStations(parts.subs) { parts.stationSubs = parts.subs }
            parts.history = await historyTask.value(within: 0.5).flatMap { $0 }
            try check()
            if let first = HomeAssembly.assemble(parts, using: HomeAssembly.basis(parts, context: context)) {
                EngineLog.write("Ana sayfa: 1. aşama \(EngineLog.ms(since: started)), \(first.sections.count) satır")
                firstPage = first
                onPartial(first)
            }
        }

        // Phase 2. The artists you follow, now that the library's first page is in.
        let subs = await subsTask.value
        try check()
        parts.subs = subs
        parts.history = await historyTask.value
        Self.logYouTubeRows(parts)
        let (followed, hybridNow) = context.artists(for: subs)
        // Artist pages: "fans also like" for the two "benzer" rows.
        let pageIds = Array(Set(hybridNow.prefix(2).compactMap(\.browseId)))
        async let artistPagesTask = secondary { await HomeSources.pages(engine, pageIds.map { ($0, String?.none) }) }
        // Pictures the page shows: the two "benzer" rows' artists, the top mixes' artists and
        // the stations (the ones the first step has read come from memory). Only those: each
        // is a request of its own, and YouTube answers too many at once with 429.
        var stationDraw = SeededRandom(seed: parts.seed)
        let stationIds = context.stationArtists(for: parts.stationSubs ?? subs, using: &stationDraw).compactMap(\.browseId)
        let mixIds = context.topArtists.compactMap { HomeMedia.artistId($0.name, in: $0.seed) }
        let newIds = Array(Set(hybridNow.prefix(2).compactMap(\.browseId) + mixIds + stationIds))
        // Without subscriptions the stations come from the charts: here and worldwide.
        let needsCharts = context.needsChartStations(subs)
        async let localChartsTask = secondary { () -> BrowsePage? in
            guard needsCharts else { return nil }
            return try? await engine.browse("FEmusic_charts", params: nil)
        }
        async let newPhotosTask = engine.channelPhotos(newIds, retry: false)
        await libraryTask
        try check()
        parts.playlists = engine.library.playlists
        // Songs of three of your saved playlists, picked at random.
        let saved = parts.playlists.filter { wanted($0) && $0.browseId != nil }.shuffled().prefix(3)
        async let savedTask = secondary { await HomeSources.pages(engine, saved.map { ($0.browseId ?? "", $0.params) }) }
        let genres = try await context.prepareGenres(for: parts.playlists)
        try check()
        let setQueries = genres.map { "\($0) dj set" } + context.setSearchArtists(followed).prefix(2).map { "\($0) set" }
        let setSeeds = context.setSeeds
        async let setsTask = secondary {
            await HomeSources.longSets(engine, seeds: setSeeds, queries: setQueries)
        }

        // The showcase, as soon as its set is chosen: the rest of the second step goes on.
        if let onPartial, let picksTask, parts.picks == nil {
            let picks = await picksTask.value
            await ScrollActivity.pause()
            try check()
            parts.picks = picks
            EngineLog.write("Ana sayfa: vitrin \(picks.count) kartla açılıyor (\(picks.filter { $0.kind == .video }.count) video), \(EngineLog.ms(since: started))")
            if let page = firstPage.flatMap({ HomePicks.placed(picks, in: $0) }) { onPartial(page) }
        }

        parts.feed = await feedTask
        parts.charts = await chartsTask.value
        parts.localCharts = await localChartsTask
        parts.editorial = await editorialTask.value
        parts.artistPages = Dictionary(zip(pageIds, await artistPagesTask), uniquingKeysWith: { a, _ in a })
        parts.savedSongs = (await savedTask).flatMap { $0.sections.flatMap(\.items) }.filter { $0.isTrack && wanted($0) }
        parts.followedNew = await followedNewTask.value
        parts.photos.merge(await newPhotosTask) { a, _ in a }
        try check()

        // Known now that the charts are in: the mixes' artists (their covers become the
        // artist's square picture, like YouTube Music's own artist mixes), and the stations
        // taken from the charts.
        // Putting the page together takes the main thread some 50–100 ms, and so does showing
        // it: from the second step on, it waits for a pause in the scrolling.
        await ScrollActivity.pause()
        let full = HomeAssembly.basis(parts, context: context)
        parts.photos.merge(await engine.channelPhotos(Array(Set(Array(full.mixArtist.values) + full.stationArtists.compactMap(\.browseId))), retry: false)) { a, _ in a }
        await ScrollActivity.pause()
        try check()
        if let onPartial, let second = HomeAssembly.assemble(parts, using: full) {
            EngineLog.write("Ana sayfa: 2. aşama \(EngineLog.ms(since: started)), \(second.sections.count) satır")
            onPartial(second)
        }

        // Last: "Senin için bildirimler" (what the bell lists, newest first), "Senin için
        // seçildi" where nothing was shown yet (a refresh behind the page), and the long sets.
        let bell = await bellTask
        await ScrollActivity.pause()
        try check()
        async let notesTask = secondary { await HomeNotifications.notificationRow(engine, bell) }
        let finalCandidates = await pick(within: nil)
        // The picks already on screen stay as they are; these only fill what is missing. A
        // source that didn't answer leaves no gap either way.
        let opened = onPartial == nil ? [] : parts.picks ?? []
        parts.picks = opened.isEmpty
            ? HomePicks.filled(finalCandidates, with: parts.picks ?? [], session: session, wanted: wanted)
            : HomePicks.filled(opened, with: finalCandidates, session: session, wanted: wanted)
        HomePicks.keep(parts.picks ?? [], session: session)
        parts.noteItems = await notesTask.filter(wanted)
        await ScrollActivity.pause()
        try check()
        // Shown without waiting for the long sets.
        if let onPartial, let third = HomeAssembly.assemble(parts, using: full) {
            let kept = Set(opened.map(\.recommendationKey))
            let changed = opened.isEmpty ? 0 : (parts.picks ?? []).filter { !kept.contains($0.recommendationKey) }.count
            EngineLog.write("Ana sayfa: 3. aşama \(EngineLog.ms(since: started)), \(parts.picks?.count ?? 0) seçim, \(changed) yeni")
            onPartial(third)
        }
        parts.sets = await setsTask
        await ScrollActivity.pause()
        try check()
        guard let page = HomeAssembly.assemble(parts, using: full) else { throw LoadError() }
        EngineLog.write("Ana sayfa: tamamı \(EngineLog.ms(since: started)), \(page.sections.count) satır")
        return page
    }

    /// What YouTube gave for the rows made from it alone, for the log.
    private static func logYouTubeRows(_ parts: HomeParts) {
        let again = parts.music.sections.first { HomeContentRules.isListenAgain($0) }
        EngineLog.write("Ana sayfa: YouTube geçmişi \(HomeMedia.recent(parts.history, limit: 500).count) şarkı, "
                        + (again.map { "yeniden dinle \($0.items.count) öğe (\($0.items.filter(\.isTrack).count) şarkı)" }
                           ?? "yeniden dinle satırı yok; gelenler: \(parts.music.sections.map(\.title).joined(separator: " | "))"))
    }

    /// Runs behind the page's first requests (RequestGate's normal line).
    private static func secondary<T>(_ work: () async throws -> T) async rethrows -> T {
        try await RequestGate.Priority.$forced.withValue(.normal) { try await work() }
    }
}
