import Foundation

/// Pages by address: from memory while current (PageCache), otherwise fetched and kept.
/// The app's views (through AppModel.page) and the engine's own builders (the home page,
/// the bell, release checks) all load pages here, so a page opened lately isn't fetched
/// again by either, and the engine never reaches up into the app layer for one.
extension YTMusic {
    /// YouTube Music no longer serves "FEmusic_podcasts" (404). Try the podcasts page ids
    /// it uses now, then fall back to the home page's own "Podcast'ler" chip — the same
    /// feed the website shows for podcasts.
    private func podcastsPage(force: Bool) async throws -> BrowsePage {
        let account = accountTask
        for id in ["FEmusic_non_music_audio", "FEmusic_podcasts"] {
            guard account.isCurrent else { throw CancellationError() }
            if let p = try? await browse(id, params: nil, force: force), !p.sections.isEmpty { return p }
        }
        guard account.isCurrent else { throw CancellationError() }
        let homePage = try await home(params: nil)
        guard account.isCurrent else { throw CancellationError() }
        if let chip = homePage.chips.first(where: { YTWords.says($0.title, .podcasts) }),
           chip.params != nil || chip.browseId != nil {
            return try await home(params: chip.params, browseId: chip.browseId)
        }
        throw EngineError.js(M.t("Bu hesapta podcast sayfası bulunamadı.", "No podcast page was found for this account."))
    }

    /// The page from memory while it is current (see PageCache), otherwise fetched again.
    /// `force`: fetch it in any case.
    func page(for target: BrowseTarget, force: Bool = false) async throws -> BrowsePage {
        guard accountTask.isCurrent else { throw CancellationError() }
        let session = sessionID
        let key = PageCache.page(target)
        let cache = PageCache.shared
        if !force, cache.isFresh(key), let kept = cache.value(key, as: BrowsePage.self) { return kept }
        var page: BrowsePage
        if target.kind == .mix {
            page = try await mixPage(target)
        } else if target.browseId == "FEmusic_podcasts" {
            page = try await podcastsPage(force: force)
        } else {
            page = try await browse(target.browseId, params: target.params, force: force)
            if let shape = page.shape {
                EngineLog.write("Sayfa \(target.browseId)\(target.params == nil ? "" : " (params)"): "
                                + "\(page.sections.isEmpty ? "boş, içinde: " : "")\(shape)")
            }
        }
        // A mix YouTube Music builds as it plays (Supermix'im…): its page comes without songs,
        // so they come from the queue it would play, under the page's own title and cover.
        guard session == sessionID, !Task.isCancelled else { throw CancellationError() }
        if target.kind != .mix, target.browseId.hasPrefix("VLRD"),
           !page.sections.contains(where: { $0.layout == .list && $0.hasTracks }) {
            let list = String(target.browseId.dropFirst(2))
            let h = page.header
            let mix = BrowseTarget(browseId: list, params: h?.play ?? watchPlaylistEndpoint(list), kind: .mix,
                                   title: h?.title ?? target.title, cover: h?.thumbnail, about: h?.subtitle)
            if let songs = try? await mixPage(mix), songs.sections.contains(where: \.hasTracks) {
                page = songs
            }
        }
        try Task.checkCancellation()
        guard session == sessionID else { throw CancellationError() }
        cache.store(page, for: key, lifetime: PageCache.lifetime(for: target, page))
        return page
    }

    /// The page kept in memory, current or not (shown at once while a newer one loads).
    func keptPage(for target: BrowseTarget) -> BrowsePage? {
        PageCache.shared.value(PageCache.page(target), as: BrowsePage.self)
    }
}

// MARK: - A video's title by its id (oEmbed)

extension YTMusic {
    /// A YouTube video id: eleven letters, digits, "-" or "_".
    nonisolated static func isVideoId(_ id: String) -> Bool {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        return id.count == 11 && id.allSatisfy { allowed.contains($0) }
    }

    /// YouTube's public oEmbed address for a video (nil for anything that isn't an id).
    nonisolated static func oEmbedURL(videoId: String) -> URL? {
        guard isVideoId(videoId) else { return nil }
        var c = URLComponents(string: "https://www.youtube.com/oembed")
        c?.queryItems = [URLQueryItem(name: "format", value: "json"),
                         URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoId)")]
        return c?.url
    }

    /// A video's title and channel from YouTube's public oEmbed answer (no account, no
    /// cookies); nil when it has none (removed, private) or the id isn't one.
    func oEmbedInfo(videoId: String) async -> (title: String, author: String)? {
        guard let url = Self.oEmbedURL(videoId: videoId),
              let (data, response) = try? await NoCacheSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["title"] as? String else { return nil }
        return (title, json["author_name"] as? String ?? "")
    }
}

// MARK: - Catalog and search

extension YTMusic {
    func home(params: String?, browseId: String? = nil) async throws -> BrowsePage {
        try await call("home", ["params": params ?? "", "browseId": browseId ?? ""])
    }

    /// Regular YouTube's home feed (music only when YouTube offers that filter).
    func youtubeHome() async throws -> YouTubeFeed {
        try await call("ytHome")
    }

    func youtubeSubscriptions() async throws -> YouTubeFeed {
        guard accountTask.isCurrent else { throw CancellationError() }
        return try await catalog.youtubeSubscriptions()
    }

    /// The account's YouTube notifications (the bell) of the last `days` days, newest
    /// first. Read only: nothing is marked as seen or read on YouTube.
    func youtubeNotifications(days: Int) async throws -> NotificationFeed {
        try await call("ytNotifications", ["days": days])
    }

    /// A video's channel and category (one request).
    func youtubeVideoInfo(_ videoId: String) async -> YouTubeVideoInfo? {
        try? await call("ytVideoInfo", ["videoId": videoId])
    }

    /// The day an album or single came out (its first song's publish date), if YouTube says.
    func releaseDate(_ browseId: String) async -> Date? {
        guard let text = (try? await call("releaseDate", ["browseId": browseId], as: String?.self)) ?? nil else { return nil }
        return Inbox.day(text)
    }

    /// Regular YouTube search (`long`: only videos over 20 minutes; `token`: its next page).
    func youtubeSearch(_ query: String, long: Bool, token: String? = nil) async throws -> YouTubeFeed {
        var args: [String: Any] = ["query": query, "long": long]
        if let token { args["token"] = token }
        return try await call("ytSearch", args)
    }

    func searchSuggestions(_ query: String) async throws -> SearchSuggestions {
        try await catalog.searchSuggestions(query)
    }

    /// Artists the account is subscribed to: the library's list. At start-up it waits for
    /// that list to be read to its end instead of reading the same list again page
    /// by page; asked for on its own only when the library has none (not loaded, or failed).
    /// Asking each time cost a request per page and, when YouTube limited requests (429),
    /// left the pages without your artists.
    func subscribedArtists() async throws -> [MediaItem] {
        let account = accountTask
        if library.artists.isEmpty { await libraryReady() }
        // All of them, not the first page's 25; not longer than a few seconds, though.
        let store = libraryStore
        _ = await Task { await store.pagesDone(.artists) }.value(within: 8)
        guard account.isCurrent else { throw CancellationError() }
        if !library.artists.isEmpty { return library.artists }
        return try await catalog.subscribedArtists()
    }

    /// A page as YouTube Music shows it in another country (`region` nil: the account's own).
    func browse(_ browseId: String, params: String?, region: String? = nil, force: Bool = false) async throws -> BrowsePage {
        guard accountTask.isCurrent else { throw CancellationError() }
        return try await catalog.page(.browse(browseId, params: params, region: region), force: force)
    }

    /// YouTube Music's charts for the whole world.
    func globalCharts() async throws -> BrowsePage {
        guard accountTask.isCurrent else { throw CancellationError() }
        return try await catalog.page(.globalCharts)
    }

    /// A mood or genre's covers: its top lists' pictures, the first one being its own
    /// (empty when it can't be read).
    func categoryCovers(browseId: String, params: String?) async -> [String] {
        (try? await call("categoryCovers", ["browseId": browseId, "params": params ?? ""], as: [String].self)) ?? []
    }

    func channelPhotos(_ ids: [String], retry: Bool = true) async -> [String: String] {
        guard accountTask.isCurrent else { return [:] }
        return await catalog.channelPhotos(ids, retry: retry)
    }


    /// What regular YouTube suggests next to a video.
    func youtubeRelated(_ videoId: String) async throws -> YouTubeFeed {
        try await call("ytRelated", ["videoId": videoId])
    }

    /// A mix as a page (mixes have none on YouTube Music): the queue YouTube Music builds
    /// for it, under the mix's own title, subtitle and cover. `target.params`: its endpoint.
    func mixPage(_ target: BrowseTarget) async throws -> BrowsePage {
        let endpoint = target.params ?? ""
        let q: WatchQueue = try await call("watchQueue", ["endpoint": endpoint, "context": ""])
        var seen = Set<String>()
        let items = q.items.compactMap { e -> MediaItem? in
            guard let v = e.videoId, seen.insert(v).inserted else { return nil }
            let song = e.videoType == nil || e.videoType == "MUSIC_VIDEO_TYPE_ATV"
            return MediaItem(uid: "mix-\(target.browseId)-\(v)", kind: song ? .song : .video, title: e.title,
                             subtitle: e.subtitle, thumbnail: e.thumbnail ?? e.art, videoId: v, browseId: nil,
                             params: nil, playlistId: nil, artists: e.artists ?? [], album: e.album,
                             duration: e.duration.isEmpty ? nil : e.duration, explicit: false, play: nil,
                             wide: false, color: nil)
        }
        let header = PageHeader(style: .collection, title: target.title ?? "", subtitle: target.about ?? "",
                                secondSubtitle: M.t("\(items.count) şarkı", "\(M.count(items.count, "song", "songs"))"), strapline: "",
                                description: "", thumbnail: target.cover, strapThumb: nil, subscribers: "",
                                play: endpoint, shuffle: nil, radio: nil, artists: [])
        let list = Shelf(id: "mix-songs", title: "", strapline: nil, layout: .list, items: items,
                         more: nil, continuation: nil, top: nil)
        return BrowsePage(header: header, chips: [], sections: [list], continuation: nil)
    }

    func more(_ token: String) async throws -> MoreResult {
        try await call("more", ["token": token])
    }

    func search(_ query: String, params: String?) async throws -> BrowsePage {
        guard accountTask.isCurrent else { throw CancellationError() }
        return try await catalog.page(.search(query, params: params))
    }

    func searchMore(_ token: String) async throws -> MoreResult {
        try await call("searchMore", ["token": token])
    }

    func tracklist(videoId: String, duration: Double) async -> Setlist? {
        await catalog.tracklist(videoId: videoId, duration: duration)
    }

    func cachedVideoDuration(_ videoId: String) -> String? {
        catalog.cachedVideoDuration(videoId)
    }

    func videoDuration(_ videoId: String) async -> String? {
        guard accountTask.isCurrent else { return nil }
        return await catalog.videoDuration(videoId)
    }

    func lyrics(videoId: String) async throws -> LyricsData {
        try await call("lyrics", ["videoId": videoId])
    }
}
