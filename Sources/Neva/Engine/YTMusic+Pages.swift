import Foundation

/// Pages by address: from memory while current (PageCache), otherwise fetched and kept.
/// The app's views (through AppModel.page) and the engine's own builders (the home page,
/// the bell, release checks) all load pages here, so a page opened lately isn't fetched
/// again by either, and the engine never reaches up into the app layer for one.
extension YTMusic {
    /// YouTube Music no longer serves "FEmusic_podcasts" (404). Try the podcasts page ids
    /// it uses now, then fall back to the home page's own "Podcast'ler" chip — the same
    /// feed the website shows for podcasts.
    private func podcastsPage() async throws -> BrowsePage {
        for id in ["FEmusic_non_music_audio", "FEmusic_podcasts"] {
            if let p = try? await browse(id, params: nil), !p.sections.isEmpty { return p }
        }
        let homePage = try await home(params: nil)
        let tr = Locale(identifier: "tr_TR")
        if let chip = homePage.chips.first(where: { $0.title.lowercased(with: tr).contains("podcast") }),
           chip.params != nil || chip.browseId != nil {
            return try await home(params: chip.params, browseId: chip.browseId)
        }
        throw EngineError.js(M.t("Bu hesapta podcast sayfası bulunamadı.", "No podcast page was found for this account."))
    }

    /// The page from memory while it is current (see PageCache), otherwise fetched again.
    /// `force`: fetch it in any case.
    func page(for target: BrowseTarget, force: Bool = false) async throws -> BrowsePage {
        let key = PageCache.page(target)
        let cache = PageCache.shared
        if !force, cache.isFresh(key), let kept = cache.value(key, as: BrowsePage.self) { return kept }
        var page: BrowsePage
        if target.kind == .mix {
            page = try await mixPage(target)
        } else if target.browseId == "FEmusic_podcasts" {
            page = try await podcastsPage()
        } else {
            page = try await browse(target.browseId, params: target.params)
            if let shape = page.shape {
                EngineLog.write("Sayfa \(target.browseId)\(target.params == nil ? "" : " (params)"): "
                                + "\(page.sections.isEmpty ? "boş, içinde: " : "")\(shape)")
            }
        }
        // A mix YouTube Music builds as it plays (Supermix'im…): its page comes without songs,
        // so they come from the queue it would play, under the page's own title and cover.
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
