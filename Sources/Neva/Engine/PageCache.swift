import Foundation

/// A low-cost proxy for retained media. Count shelf slots, including featured
/// items, without walking strings, artwork or individual track metadata.
protocol PageCacheContent {
    var cachedItemCount: Int { get }
}

extension Shelf {
    var cachedItemCount: Int { items.count + (top == nil ? 0 : 1) }
}

extension BrowsePage: PageCacheContent {
    var cachedItemCount: Int { sections.reduce(0) { $0 + $1.cachedItemCount } }
}

extension Array: PageCacheContent where Element == MediaItem {
    var cachedItemCount: Int { count }
}

/// Pages kept in memory while the app runs, so going back to a page shows it at once
/// instead of fetching it again. Nothing is written to disk: quitting the app empties it,
/// and so does signing in or out.
///
/// Each kind of page has a lifetime. A page past it still shows at once; it is fetched
/// again behind it and the rows that changed fade in. Nothing is fetched while the app
/// is in the background: a page is checked when it shows, and while it is on screen.
@MainActor
final class PageCache {
    static let shared = PageCache { YTMusic.shared.listenCount }

    enum Lifetime {
        static let home: TimeInterval = 15 * 60
        static let page: TimeInterval = 15 * 60
        /// The account's own lists: playlists it owns, liked songs, history.
        static let personal: TimeInterval = 5 * 60
        static let search: TimeInterval = 5 * 60
    }

    /// The home page is also rebuilt once this many songs have been heard since it was built.
    static let homeListens = 5

    private struct Entry {
        let value: Any
        let cost: Int
        var expires: Date
        /// Songs heard (YTMusic.listenCount) when it was stored.
        let listens: Int
    }

    private var entries: [String: Entry] = [:]
    /// Least recently stored or visited first. Pure lookups never change order.
    private var order: [String] = []
    /// The home page and New Releases keep the artist and album pages they read here too
    /// (some 40 at a time), so there is room for those and the pages opened.
    private let limit = 120
    private let searchLimit = 10
    private let itemLimit: Int
    private var itemCount = 0
    /// Keep a small window of actual visits ahead of background reads.
    private var visits: [String] = []
    private let visitLimit = 20

    private let listenCount: () -> Int

    init(itemLimit: Int = 24_000, listenCount: @escaping () -> Int) {
        self.itemLimit = itemLimit
        self.listenCount = listenCount
    }

    // MARK: Keys

    static func home(_ chip: FilterChip?) -> String { "home|" + (chip?.id ?? "") }
    static func page(_ target: BrowseTarget) -> String { "page|\(target.browseId)|\(target.params ?? "")" }
    static func search(_ query: String) -> String { "search|" + query.lowercased() }
    /// The same search on regular YouTube (SearchView.YouTubeResults).
    static func youtubeSearch(_ query: String) -> String { "youtube|" + query.lowercased() }

    static func lifetime(for target: BrowseTarget, _ page: BrowsePage) -> TimeInterval {
        let id = target.browseId
        if id == "VLLM" || id == "FEmusic_history" || id.hasPrefix("FEmusic_library") || id.hasPrefix("FEmusic_liked")
            || page.header?.editable == true {
            return Lifetime.personal
        }
        return Lifetime.page
    }

    // MARK: Reading

    /// Call from a page loading task, never from SwiftUI body evaluation.
    /// Record misses too, so a newly fetched page has priority on insertion.
    func visit(_ key: String) {
        visits.removeAll { $0 == key }
        visits.append(key)
        if visits.count > visitLimit { visits.removeFirst() }
        if entries[key] != nil, order.last != key {
            order.removeAll { $0 == key }
            order.append(key)
        }
    }

    func value<T>(_ key: String, as type: T.Type = T.self) -> T? {
        entries[key]?.value as? T
    }

    /// Kept and still current: no need to fetch it again.
    func isFresh(_ key: String) -> Bool {
        isFresh(key, at: Date())
    }

    private func isFresh(_ key: String, at now: Date) -> Bool {
        guard let e = entries[key], now < e.expires else { return false }
        if key.hasPrefix("home|") {
            return listenCount() - e.listens < Self.homeListens
        }
        return true
    }

    /// When the page stops being current (nil: not kept).
    func expiry(_ key: String) -> Date? {
        entries[key]?.expires
    }

    // MARK: Writing

    func store(_ value: Any, for key: String, lifetime: TimeInterval) {
        let cost = max(1, (value as? any PageCacheContent)?.cachedItemCount ?? 1)
        // The view can still display an oversized response. Don't flush other
        // pages for a value that cannot fit, or leave its previous version.
        guard cost <= itemLimit else { drop([key]); return }
        itemCount -= entries[key]?.cost ?? 0
        entries[key] = Entry(value: value, cost: cost, expires: Date().addingTimeInterval(lifetime),
                             listens: listenCount())
        itemCount += cost
        order.removeAll { $0 == key }
        order.append(key)
        if key.hasPrefix("search|") {
            let searches = order.filter { $0.hasPrefix("search|") }
            if searches.count > searchLimit { drop([searches[0]]) }
        }
        // A just-published partial home has a zero lifetime but is still
        // useful for an immediate return while the next phase loads.
        trim(count: limit, items: itemLimit, now: Date(), inserting: key)
    }

    private func trim(count: Int, items: Int, now: Date, inserting: String? = nil) {
        guard entries.count > count || itemCount > items else { return }
        let protected = Set(visits)
        var stale = [String](), background = [String](), opened = [String]()
        for key in order {
            if key != inserting, !isFresh(key, at: now) { stale.append(key) }
            else if protected.contains(key) { opened.append(key) }
            else { background.append(key) }
        }
        var victims = [String]()
        var remaining = itemCount
        for key in stale + background + opened {
            if entries.count - victims.count <= count && remaining <= items { break }
            remaining -= entries[key]?.cost ?? 0
            victims.append(key)
        }
        drop(victims)
    }

    /// Pages to fetch again the next time they show (meanwhile they still show at once).
    func markStale(where match: (String) -> Bool) {
        for key in Array(entries.keys) where match(key) {
            entries[key]?.expires = .distantPast
        }
    }

    /// Pages that would show something no longer true (an artist's page right after
    /// subscribing): gone, so they load anew.
    func forget(where match: (String) -> Bool) {
        drop(entries.keys.filter(match))
    }

    /// Visible pages are owned by their views. Drop only the shared copies.
    func trimForMemoryPressure(critical: Bool, now: Date = Date()) {
        if critical {
            clear()
            return
        }
        drop(order.filter { !isFresh($0, at: now) })
        trim(count: limit / 2, items: itemLimit / 2, now: now)
    }

    func clear() {
        entries = [:]
        order = []
        visits = []
        itemCount = 0
    }

    private func drop(_ keys: [String]) {
        let gone = Set(keys)
        for key in gone { itemCount -= entries.removeValue(forKey: key)?.cost ?? 0 }
        visits.removeAll { gone.contains($0) }
        order.removeAll { gone.contains($0) }
    }
}

private extension MediaItem {
    func hashContent(into h: inout Hasher) {
        h.combine(kind)
        h.combine(videoId)
        h.combine(browseId)
        h.combine(playlistId)
        h.combine(setVideoId)
        h.combine(params)
        h.combine(title)
        h.combine(subtitle)
        h.combine(thumbnail)
        h.combine(artists)
        h.combine(album)
        h.combine(duration)
        h.combine(explicit)
        h.combine(wide)
        h.combine(color)
        h.combine(avatar)
        h.combine(unread)
        h.combine(plays)
        if videoId == nil && browseId == nil && playlistId == nil { h.combine(play) }
    }
}

extension Shelf {
    /// Changes when the row's items change: a row refreshed with other items fades over,
    /// an unchanged one stays as it is.
    var contentKey: String {
        var h = Hasher()
        // Bridge ids are allocated anew on every parse. Compare ordered content
        // separately from SwiftUI identity, including duplicate playlist entries.
        h.combine(title)
        h.combine(strapline)
        h.combine(layout)
        h.combine(more)
        h.combine(continuation != nil)
        h.combine(top != nil)
        h.combine(pending == true)
        if let top { top.hashContent(into: &h) }
        for item in items { item.hashContent(into: &h) }
        return String(h.finalize())
    }
}

extension BrowsePage {
    /// Same rows with the same items (and the same header): nothing to redraw.
    func sameContent(as other: BrowsePage) -> Bool {
        sections.map(\.contentKey) == other.sections.map(\.contentKey)
            && sameMetadata(as: other)
    }

    func sameMetadata(as other: BrowsePage) -> Bool {
        chips == other.chips && header == other.header
            && (continuation == nil) == (other.continuation == nil)
    }
}
