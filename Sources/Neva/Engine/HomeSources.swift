import Foundation

/// Cached reads used by the home rows, the inbox and new releases.
@MainActor
protocol HomePageSource: AnyObject, Sendable {
    func page(for target: BrowseTarget, force: Bool) async throws -> BrowsePage
    func search(_ query: String, params: String?) async throws -> BrowsePage
}

@MainActor
enum HomeSources {
    /// Pages fetched side by side, in the order asked (a failed one comes back empty).
    static func pages(_ engine: any HomePageSource, _ targets: [(String, String?)]) async -> [BrowsePage] {
        let empty = BrowsePage(header: nil, chips: [], sections: [], continuation: nil)
        return await withTaskGroup(of: (Int, BrowsePage).self) { group in
            for (i, t) in targets.enumerated() where !t.0.isEmpty {
                // Through the page cache: a page opened lately (or fetched for the last home
                // page) isn't fetched again, and one fetched here opens at once later.
                let target = BrowseTarget(browseId: t.0, params: t.1, kind: Self.pageKind(t.0), title: nil)
                group.addTask { @MainActor in (i, (try? await engine.page(for: target, force: false)) ?? empty) }
            }
            var out = [BrowsePage](repeating: empty, count: targets.count)
            for await (i, p) in group { out[i] = p }
            return out
        }
    }

    /// What kind of page a browse id is (artist, album or playlist), for its cache entry.
    nonisolated private static func pageKind(_ browseId: String) -> MediaKind {
        if browseId.hasPrefix("VL") { return .playlist }
        if browseId.hasPrefix("MPRE") { return .album }
        return .artist
    }

    /// Sets similar to the ones you finished (`related`), and searches (genres you listen to,
    /// your artists) for long videos (`searched`, still checked against what you listen to).
    static func longSets(_ engine: YTMusic, seeds: [String], queries: [String])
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

    /// YouTube Music's editorial ("RDCLAK…") playlists, local and worldwide in turn: the
    /// explore, charts and mood / genre pages here, and the explore and mood / genre pages as
    /// shown in the US.
    static func editorialPlaylists(_ engine: YTMusic) async -> [MediaItem] {
        async let local = editorialFrom(engine, region: nil)
        async let world = editorialFrom(engine, region: "US")
        let (l, w) = await (local, world)
        return HomeMixing.unique(HomeMixing.interleave(l, w), limit: 80)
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
        let official = lists.map { $0.filter { HomeContentRules.isOfficial($0) } }
        // Round robin over the sources, so no single page fills the row.
        var out: [MediaItem] = []
        for i in 0..<(official.map(\.count).max() ?? 0) {
            for list in official where i < list.count { out.append(list[i]) }
        }
        return HomeMixing.unique(out, limit: 60)
    }

    private static func localCharts(_ engine: YTMusic, _ region: String?) async -> BrowsePage? {
        guard region == nil else { return nil }
        return try? await engine.browse("FEmusic_charts", params: nil)
    }
}
