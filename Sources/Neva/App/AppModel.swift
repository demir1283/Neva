import SwiftUI
import Observation

struct BrowseTarget: Hashable {
    var browseId: String
    var params: String?
    var kind: String
    var title: String?
    /// Set on an artist's popular songs list: the page gets a made cover with the artist's
    /// name ("<Artist> · Popüler şarkılar") instead of a picture.
    var coverArtist: String? = nil
    /// A mix's page (kind "mix", `params` its play endpoint): its cover and subtitle,
    /// which no YouTube Music page gives.
    var cover: String? = nil
    var about: String? = nil

    static let likedSongs = BrowseTarget(browseId: "VLLM", params: nil, kind: "playlist", title: M.t("Beğenilen Müzikler", "Liked Music"))
}

/// Top-level destinations in the sidebar.
enum SidebarItem: Hashable {
    case search
    case home
    case explore
    case charts
    case moods
    case newReleases
    case podcasts
    case library
    case liked
    case history
    case summary
    case playlist(BrowseTarget)

    var title: String {
        switch self {
        case .search: return M.t("Ara", "Search")
        case .home: return M.t("Ana Sayfa", "Home")
        case .explore: return M.t("Keşfet", "Explore")
        case .charts: return M.t("Listeler", "Charts")
        case .moods: return M.t("Ruh Hali ve Türler", "Moods & Genres")
        case .newReleases: return M.t("Yeni Çıkanlar", "New Releases")
        case .podcasts: return M.t("Podcast'ler", "Podcasts")
        case .library: return M.t("Kitaplık", "Library")
        case .liked: return M.t("Beğenilen Müzikler", "Liked Music")
        case .history: return M.t("Geçmiş", "History")
        case .summary: return M.t("Dinleme Özetin", "Your Listening")
        case .playlist(let t): return t.title ?? M.t("Çalma Listesi", "Playlist")
        }
    }

    var icon: String {
        switch self {
        case .search: return "magnifyingglass"
        case .home: return "house"
        case .explore: return "globe"
        case .charts: return "chart.line.uptrend.xyaxis"
        case .moods: return "theatermasks"
        case .newReleases: return "sparkles"
        case .podcasts: return "mic"
        case .library: return "square.stack"
        case .liked: return "heart.fill"
        case .history: return "clock.arrow.circlepath"
        case .summary: return "chart.bar.xaxis"
        case .playlist: return "music.note.list"
        }
    }

    /// Generic YouTube Music browse page behind this item, if any.
    var browseTarget: BrowseTarget? {
        switch self {
        case .explore: return BrowseTarget(browseId: "FEmusic_explore", params: nil, kind: "browse", title: title)
        case .charts: return BrowseTarget(browseId: "FEmusic_charts", params: nil, kind: "browse", title: title)
        case .moods: return BrowseTarget(browseId: "FEmusic_moods_and_genres", params: nil, kind: "browse", title: title)
        case .newReleases: return BrowseTarget(browseId: "FEmusic_new_releases", params: nil, kind: "browse", title: title)
        case .podcasts: return BrowseTarget(browseId: "FEmusic_podcasts", params: nil, kind: "browse", title: title)
        case .history: return BrowseTarget(browseId: "FEmusic_history", params: nil, kind: "browse", title: title)
        case .liked: return .likedSongs
        case .playlist(let t): return t
        default: return nil
        }
    }
}

enum PanelMode: Hashable {
    case nowPlaying
    case lyrics
    case queue
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case playlists, albums, artists, podcasts
    var id: String { rawValue }
    var title: String {
        switch self {
        case .playlists: return M.t("Çalma Listeleri", "Playlists")
        case .albums: return M.t("Albümler", "Albums")
        case .artists: return M.t("Sanatçılar", "Artists")
        case .podcasts: return M.t("Podcast'ler", "Podcasts")
        }
    }
    /// The YouTube Music page the list comes from.
    var browseId: String {
        switch self {
        case .playlists: return "FEmusic_liked_playlists"
        case .albums: return "FEmusic_liked_albums"
        // The artists followed, not everyone with a song in the library.
        case .artists: return "FEmusic_library_corpus_artists"
        case .podcasts: return "FEmusic_library_non_music_audio_list"
        }
    }
    /// What the list shows of its page: the podcasts list also holds YouTube's own
    /// "New episodes" list, which isn't a saved show.
    func keeps(_ item: MediaItem) -> Bool {
        self != .podcasts || (item.browseId?.hasPrefix("MPSP") ?? false)
    }
}

/// The order of a library list. Kept per list.
enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, az, za
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recent: return M.t("Son eklenen", "Recently added")
        case .az: return M.t("A–Z", "A–Z")
        case .za: return M.t("Z–A", "Z–A")
        }
    }
    /// The order YouTube Music's own library menu asks for. YouTube may not take it on
    /// every list; the app sorts A–Z / Z–A itself either way.
    var params: String {
        switch self {
        case .recent: return "ggMGKgQIABAB"
        case .az: return "ggMGKgQIARAA"
        case .za: return "ggMGKgQIARAB"
        }
    }

    /// `items` in this order. "Son eklenen" keeps YouTube's order.
    func apply(_ items: [MediaItem]) -> [MediaItem] {
        switch self {
        case .recent: return items
        case .az: return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .za: return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        }
    }

    static func saved(_ list: LibraryFilter) -> LibrarySort {
        UserDefaults.standard.string(forKey: "librarySort.\(list.rawValue)").flatMap(LibrarySort.init) ?? .recent
    }
    func save(for list: LibraryFilter) {
        UserDefaults.standard.set(rawValue, forKey: "librarySort.\(list.rawValue)")
    }
}

/// Square tiles or rows. Kept per list.
enum LibraryLayout: String {
    case grid, list

    static func saved(_ list: LibraryFilter) -> LibraryLayout {
        UserDefaults.standard.string(forKey: "libraryLayout.\(list.rawValue)").flatMap(LibraryLayout.init) ?? .grid
    }
    func save(for list: LibraryFilter) {
        UserDefaults.standard.set(rawValue, forKey: "libraryLayout.\(list.rawValue)")
    }
}

/// A short note above the player bar ("Sıraya eklendi"), gone after a moment.
struct AppNotice: Equatable {
    let id = UUID()
    let text: String
    let icon: String
}

/// UI-level state: sidebar selection, navigation stack, side panels, search text.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let engine: YTMusic

    var section: SidebarItem = .home
    var path: [BrowseTarget] = []
    /// Dominant colour of the current artwork (panel + player bar take it on).
    var artTint: Color = .clear
    var panelVisible = true
    /// Lyrics section inside the side panel (toggled from the player bar).
    var showLyrics = true
    /// The Ayarlar sheet.
    var showSettings = false
    /// "Çalma listesine ekle" sheet for this song.
    var addToPlaylistTarget: PlaylistTarget?
    /// "Yeni çalma listesi" / "Çalma listesini düzenle" sheet.
    var playlistEditor: PlaylistEditorMode?
    var libraryFilter: LibraryFilter = .playlists
    var searchQuery = ""
    var searchFocusToken = 0
    /// Recommendations the user asked not to see ("Beğenmedim", "Bana önerme"): they leave
    /// every page at once and stay out of the home page.
    private(set) var hiddenKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hiddenRecommendations") ?? [])

    /// What each hidden item was, for the list in Settings → Privacy (items hidden before
    /// 2.8 have no entry and show as an older record).
    struct HiddenInfo: Codable, Equatable {
        let title: String
        let subtitle: String
        let thumbnail: String?
        let date: Date
    }

    private(set) var hiddenInfo: [String: HiddenInfo] = {
        guard let data = UserDefaults.standard.data(forKey: "hiddenRecommendationInfo"),
              let info = try? JSONDecoder().decode([String: HiddenInfo].self, from: data) else { return [:] }
        return info
    }()

    /// Hidden items, the latest first.
    var hiddenByDate: [String] {
        hiddenKeys.sorted { a, b in
            let da = hiddenInfo[a]?.date ?? .distantPast, db = hiddenInfo[b]?.date ?? .distantPast
            return da != db ? da > db : a < b
        }
    }

    private func saveHidden() {
        let keep = Array(hiddenByDate.prefix(1000))
        UserDefaults.standard.set(keep, forKey: "hiddenRecommendations")
        let info = hiddenInfo.filter { keep.contains($0.key) }
        if let data = try? JSONEncoder().encode(info) {
            UserDefaults.standard.set(data, forKey: "hiddenRecommendationInfo")
        }
    }

    func hide(_ item: MediaItem) {
        let key = item.recommendationKey
        withAnimation(.soft) {
            _ = hiddenKeys.insert(key)
            hiddenInfo[key] = HiddenInfo(title: item.title, subtitle: item.subtitle, thumbnail: item.thumbnail, date: Date())
        }
        saveHidden()
    }

    /// "Bana önerme" on a song in "Sıradaki": out of the queue at once (the engine's
    /// dislike takes it out of this and every later queue), and off every page.
    func notInterested(_ entry: QueueEntry) {
        guard let v = entry.videoId else { return }
        withAnimation(.soft) {
            engine.rate(videoId: v, status: "DISLIKE")
            _ = hiddenKeys.insert(v)
            hiddenInfo[v] = HiddenInfo(title: entry.title, subtitle: entry.subtitle, thumbnail: entry.thumbnail, date: Date())
        }
        saveHidden()
    }

    /// Fills in what an older hidden item was (looked up when the list is shown).
    func describeHidden(_ key: String, as info: HiddenInfo) {
        guard hiddenKeys.contains(key), hiddenInfo[key] == nil else { return }
        hiddenInfo[key] = info
        saveHidden()
    }

    func unhide(_ item: MediaItem) {
        unhide(key: item.recommendationKey)
    }

    /// Back on every page; a disliked song is no longer disliked on YouTube either.
    func unhide(key: String) {
        withAnimation(.soft) {
            _ = hiddenKeys.remove(key)
            hiddenInfo[key] = nil
        }
        if engine.isDisliked(key) { engine.rate(videoId: key, status: "INDIFFERENT") }
        saveHidden()
    }

    func unhideAll() {
        for key in hiddenKeys where engine.isDisliked(key) { engine.rate(videoId: key, status: "INDIFFERENT") }
        withAnimation(.soft) {
            hiddenKeys = []
            hiddenInfo = [:]
        }
        saveHidden()
    }


    private init() {
        engine = YTMusic.shared
        // Cards ignore the pointer while a page scrolls under it (see ScrollAwareHover).
        ScrollActivity.start()
        AudioOutputs.shared.start()
    }

    // MARK: Navigation

    /// Bumped when "Ana Sayfa" is clicked while already there: back to the "Tümü" chip.
    var homeResetToken = 0

    func select(_ item: SidebarItem) {
        if item == .home && section == .home { homeResetToken += 1 }
        // Leaving the search page clears the search field (opening a result keeps it, so
        // Back returns to the same results).
        if section == .search && item != .search { searchQuery = "" }
        section = item
        path = []
    }

    /// Typing or pressing Enter in the search field: the results come to the front, also
    /// when a page opened from them (an album, an artist) is on top.
    func showSearchResults() {
        if section != .search {
            select(.search)
        } else if !path.isEmpty {
            withAnimation(.soft) { path = [] }
        }
    }

    func push(_ target: BrowseTarget) {
        if path.last == target { return }
        path.append(target)
    }

    func back() {
        if !path.isEmpty { path.removeLast() }
    }

    /// What a click on a cover does, everywhere in the app: it opens the item's page — an
    /// artist's, an album's, a playlist's; a song opens its album, an artist's radio the
    /// artist. A song or video without a known album is looked up on YouTube Music: its
    /// album, else its artist's or channel's page. A mix (no page on YouTube Music) opens
    /// the app's own page of its songs. Playing is the play button's job.
    func open(_ item: MediaItem) {
        if item.kind == "artistradio", let id = item.browseId, id.hasPrefix("UC") {
            openArtist(id)
            return
        }
        // Mixes (the app's artist mixes, YouTube Mixes): the songs the mix starts with.
        if item.kind == "mix", let ep = item.play ?? item.playlistId.map({ watchPlaylistEndpoint($0) }) {
            push(BrowseTarget(browseId: item.playlistId ?? item.uid, params: ep, kind: "mix", title: item.title,
                              cover: item.thumbnail, about: item.subtitle))
            return
        }
        if item.kind == "mix" || item.kind == "artistradio" {
            play(item)
            return
        }
        // Songs and videos: their album. (Some carry a channel/browse id too, which would
        // open an empty page.)
        if item.isTrack && ["song", "video", "unknown"].contains(item.kind), let vid = item.videoId {
            if let album = item.album?.id {
                openAlbum(album)
                return
            }
            Task {
                let meta = await engine.lookUpTrack(vid)
                if let album = meta?.album?.id {
                    openAlbum(album)
                } else if let artist = (item.artists + (meta?.artists ?? [])).first(where: { $0.id.hasPrefix("UC") }) {
                    openArtist(artist.id)
                } else {
                    play(item)
                }
            }
        } else if item.isTrack && item.kind == "episode" {
            play(item)
        } else if let id = item.browseId, id.hasPrefix("MPED") {
            // Episode page: nothing to show there, play the episode itself.
            let vid = String(id.dropFirst(4))
            engine.play(endpoint: item.play ?? watchEndpoint(videoId: vid, playlistId: nil), context: nil)
        } else if let id = item.browseId {
            // A podcast keeps its card's cover: some show pages come without one.
            push(BrowseTarget(browseId: id, params: item.params, kind: item.kind, title: item.title,
                              cover: item.kind == "podcast" ? item.thumbnail : nil))
        } else if item.isTrack {
            play(item)
        }
    }

    func openArtist(_ id: String) {
        push(BrowseTarget(browseId: id, params: nil, kind: "artist", title: nil))
    }

    func openAlbum(_ id: String) {
        push(BrowseTarget(browseId: id, params: nil, kind: "album", title: nil))
    }

    func openMore(_ more: MoreLink, title: String, artist: String? = nil) {
        if let id = more.browseId {
            let kind: String
            switch more.pageType ?? "" {
            case "MUSIC_PAGE_TYPE_ALBUM": kind = "album"
            case "MUSIC_PAGE_TYPE_PLAYLIST": kind = "playlist"
            case "MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL": kind = "artist"
            default: kind = "browse"
            }
            push(BrowseTarget(browseId: id, params: more.params, kind: kind, title: title, coverArtist: artist))
        } else if let q = more.query {
            searchQuery = q
            select(.search)
        }
    }

    func focusSearch() {
        select(.search)
        searchFocusToken += 1
    }

    func toggleLyrics() {
        guard LyricsCenter.shared.available(for: engine.track?.videoId) else { return }
        if !panelVisible { settleCovers() }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) {
            if !panelVisible {
                panelVisible = true
                showLyrics = true
            } else {
                showLyrics.toggle()
            }
        }
    }

    /// The notifications panel under the bell at the top right.
    var showInbox = false

    func toggleInbox() {
        if showInbox { closeInbox(); return }
        Inbox.shared.refreshIfStale()
        withAnimation(.soft) { showInbox = true }
    }

    func closeInbox() {
        guard showInbox else { return }
        withAnimation(.soft) { showInbox = false }
        Inbox.shared.markSeen()
    }

    /// Opens a pasted YouTube Music or YouTube link: plays a song, video or mix, or opens a
    /// playlist, album, artist or podcast page. Returns what went wrong, or nil.
    func openLink(_ text: String) async -> String? {
        guard var route = LinkRoute.parse(text) else {
            return M.t("Bu bir YouTube Music ya da YouTube bağlantısı değil", "That isn't a YouTube Music or YouTube link")
        }
        if case .resolve(let url) = route {
            guard let found = await engine.resolveLink(url) else {
                return M.t("YouTube bu bağlantıyı açamadı", "YouTube couldn't open this link")
            }
            route = found
        }
        EngineLog.write("Bağlantı açıldı: \(route)")
        switch route {
        case .watch(let v, let list):
            engine.play(endpoint: watchEndpoint(videoId: v, playlistId: list))
        case .mix(let id):
            engine.play(endpoint: watchPlaylistEndpoint(id))
        case .playlist(let id):
            push(BrowseTarget(browseId: "VL" + id, params: nil, kind: "playlist", title: nil))
        case .browse(let id, let kind):
            push(BrowseTarget(browseId: id, params: nil, kind: kind, title: nil))
        case .search(let q):
            searchQuery = q
            select(.search)
        case .resolve:
            return M.t("YouTube bu bağlantıyı açamadı", "YouTube couldn't open this link")
        }
        return nil
    }

    func togglePanel() {
        settleCovers()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) { panelVisible.toggle() }
    }

    /// While a panel moves, the covers on Moods & Genres step aside; once the cards are in
    /// their new places they come back and fan out once, like a hand of cards.
    private(set) var layoutSettling = false
    @ObservationIgnored private var settleTask: Task<Void, Never>?

    func settleCovers() {
        layoutSettling = true
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            self?.layoutSettling = false
        }
    }

    var isPanelVisible: Bool {
        get { panelVisible }
        set { panelVisible = newValue }
    }

    // MARK: Playback

    func play(_ item: MediaItem, context: String? = nil) {
        // An artist's radio (home page stations): YouTube Music's own radio for the artist.
        if item.kind == "artistradio", let id = item.browseId {
            Task {
                guard let page = try? await engine.browse(id, params: nil),
                      let ep = page.header?.radio ?? page.header?.shuffle ?? page.header?.play else { return }
                engine.play(endpoint: ep, context: nil)
            }
            return
        }
        if let ep = item.play {
            engine.play(endpoint: ep, context: context, seed: item)
        } else if let videoId = item.videoId {
            engine.play(endpoint: watchEndpoint(videoId: videoId, playlistId: context), context: nil, seed: item)
        } else if let pl = item.playlistId {
            engine.play(endpoint: watchPlaylistEndpoint(pl), context: nil)
        } else if let id = item.browseId {
            // Album / artist without a direct play endpoint: load the page and play from it.
            Task {
                guard let page = try? await engine.browse(id, params: item.params) else { return }
                if let ep = page.header?.play ?? page.header?.shuffle {
                    engine.play(endpoint: ep, context: nil)
                } else if let first = page.sections.flatMap(\.items).first(where: { $0.isTrack }), let ep = first.play {
                    engine.play(endpoint: ep, context: nil)
                }
            }
        }
    }

    /// An artist's popular songs, from the top: the full list behind "Popular songs" on the
    /// artist page (a playlist), or that list's first song, or the page's own play button.
    func playPopular(artistId: String) {
        Task {
            guard let artist = try? await self.page(for: BrowseTarget(browseId: artistId, params: nil, kind: "artist", title: nil))
            else { return }
            let songs = artist.sections.first { $0.layout == "list" && $0.hasTracks }
            if let list = songs?.more?.browseId, list.hasPrefix("VL") {
                engine.play(endpoint: watchPlaylistEndpoint(String(list.dropFirst(2))), context: nil)
            } else if let first = songs?.items.first(where: { $0.isTrack }) {
                play(first)
            } else if let ep = artist.header?.play ?? artist.header?.shuffle {
                engine.play(endpoint: ep, context: nil)
            }
        }
    }

    /// An artist's popular songs: the full list behind "Popular songs" on their page, or
    /// the few the page shows. Pages come from memory when recently opened.
    func popularSongs(artistId: String) async -> [MediaItem] {
        guard let artist = try? await page(for: BrowseTarget(browseId: artistId, params: nil, kind: "artist", title: nil))
        else { return [] }
        let songs = artist.sections.first { $0.layout == "list" && $0.hasTracks }
        if let list = songs?.more?.browseId, list.hasPrefix("VL"),
           let full = try? await page(for: BrowseTarget(browseId: list, params: nil, kind: "playlist", title: nil)) {
            let tracks = full.sections.flatMap(\.items).filter(\.isTrack)
            if !tracks.isEmpty { return tracks }
        }
        return songs?.items.filter(\.isTrack) ?? []
    }

    func shuffle(_ item: MediaItem) {
        if let pl = item.playlistId {
            engine.play(endpoint: watchPlaylistEndpoint(pl, params: "wAEB"), context: nil)
        } else {
            play(item)
        }
    }

    func addToPlaylist(_ item: MediaItem) {
        guard let v = item.videoId else { return }
        addToPlaylistTarget = PlaylistTarget(videoId: v, title: item.title,
                                       subtitle: item.artists.map(\.name).joined(separator: ", "), thumbnail: item.thumbnail)
    }

    func addCurrentToPlaylist() {
        guard let t = engine.track else { return }
        addToPlaylistTarget = PlaylistTarget(videoId: t.videoId, title: t.title, subtitle: t.artist, thumbnail: t.artwork)
    }

    // MARK: - Queue

    /// The note shown above the player bar, if any.
    var notice: AppNotice?

    func showNotice(_ text: String, icon: String) {
        let n = AppNotice(text: text, icon: icon)
        withAnimation(.soft) { notice = n }
        Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if notice?.id == n.id { withAnimation(.soft) { notice = nil } }
        }
    }

    /// Songs, episodes, albums and playlists can go into the queue (not artists, radios,
    /// podcasts as a whole or mood categories).
    func canQueue(_ item: MediaItem) -> Bool {
        if item.isTrack { return true }
        guard !["artist", "artistradio", "podcast", "category"].contains(item.kind) else { return false }
        return item.play != nil || item.playlistId != nil || item.browseId != nil
    }

    /// "Sıradaki Olarak Çal" (`next`) / "Sıraya Ekle". With nothing playing it simply plays.
    func enqueue(_ item: MediaItem, next: Bool) {
        guard engine.track != nil else { play(item); return }
        Task {
            let rows = await queueRows(for: item)
            guard !rows.isEmpty else {
                showNotice(M.t("Sıraya eklenemedi", "Couldn't add to the queue"), icon: "exclamationmark.circle")
                return
            }
            withAnimation(.soft) { engine.enqueue(rows, next: next) }
            let what = rows.count == 1 ? "“\(rows[0].title)”" : M.t("\(rows.count) şarkı", "\(rows.count) songs")
            if next {
                showNotice(M.t("\(what) sıradaki olarak çalacak", "\(what) will play next"),
                           icon: "text.line.first.and.arrowtriangle.forward")
            } else {
                showNotice(M.t("\(what) sıraya eklendi", "Added \(what) to the queue"), icon: "text.badge.plus")
            }
        }
    }

    func clearQueue() {
        withAnimation(.soft) { engine.clearUpcoming() }
        showNotice(M.t("Sıra boşaltıldı", "Queue cleared"), icon: "xmark.bin")
    }

    /// The songs behind a card: a song as its own queue describes it (large cover, album),
    /// keeping the card's title and artists; an album's or playlist's songs.
    private func queueRows(for item: MediaItem) async -> [QueueEntry] {
        if let v = item.videoId {
            var rows = await engine.queueRows(endpoint: watchEndpoint(videoId: v), single: v)
            if rows.isEmpty {
                let names = item.artists.map(\.name).joined(separator: ", ")
                rows = [QueueEntry(index: 0, title: item.title, subtitle: names.isEmpty ? item.subtitle : names,
                                   duration: item.duration ?? "", thumbnail: item.thumbnail, selected: false,
                                   videoId: v, endpoint: watchEndpoint(videoId: v),
                                   artists: item.artists.isEmpty ? nil : item.artists, album: item.album)]
            }
            if !item.title.isEmpty { rows[0].title = item.title }
            if !item.artists.isEmpty { rows[0].artists = item.artists }
            return rows
        }
        var endpoint = item.play ?? item.playlistId.map { watchPlaylistEndpoint($0) }
        if endpoint == nil, let id = item.browseId, let page = try? await engine.browse(id, params: item.params) {
            endpoint = page.header?.play ?? page.sections.flatMap(\.items).first(where: { $0.isTrack })?.play
        }
        guard let ep = endpoint else { return [] }
        return await engine.queueRows(endpoint: ep)
    }

    func startRadio(_ item: MediaItem) {
        guard let v = item.videoId else { return }
        engine.play(endpoint: watchEndpoint(videoId: v, playlistId: "RDAMVM" + v), context: nil)
    }

    // MARK: Data

    /// YouTube Music no longer serves "FEmusic_podcasts" (404). Try the podcasts page ids
    /// it uses now, then fall back to the home page's own "Podcast'ler" chip — the same
    /// feed the website shows for podcasts.
    private func podcastsPage() async throws -> BrowsePage {
        for id in ["FEmusic_non_music_audio", "FEmusic_podcasts"] {
            if let p = try? await engine.browse(id, params: nil), !p.sections.isEmpty { return p }
        }
        let home = try await engine.home(params: nil)
        let tr = Locale(identifier: "tr_TR")
        if let chip = home.chips.first(where: { $0.title.lowercased(with: tr).contains("podcast") }),
           chip.params != nil || chip.browseId != nil {
            return try await engine.home(params: chip.params, browseId: chip.browseId)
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
        if target.kind == "mix" {
            page = try await engine.mixPage(target)
        } else if target.browseId == "FEmusic_podcasts" {
            page = try await podcastsPage()
        } else {
            page = try await engine.browse(target.browseId, params: target.params)
            if let shape = page.shape {
                EngineLog.write("Sayfa \(target.browseId)\(target.params == nil ? "" : " (params)"): "
                                + "\(page.sections.isEmpty ? "boş, içinde: " : "")\(shape)")
            }
        }
        // A mix YouTube Music builds as it plays (Supermix'im…): its page comes without songs,
        // so they come from the queue it would play, under the page's own title and cover.
        if target.kind != "mix", target.browseId.hasPrefix("VLRD"),
           !page.sections.contains(where: { $0.layout == "list" && $0.hasTracks }) {
            let list = String(target.browseId.dropFirst(2))
            let h = page.header
            let mix = BrowseTarget(browseId: list, params: h?.play ?? watchPlaylistEndpoint(list), kind: "mix",
                                   title: h?.title ?? target.title, cover: h?.thumbnail, about: h?.subtitle)
            if let songs = try? await engine.mixPage(mix), songs.sections.contains(where: \.hasTracks) {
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

    // MARK: Refresh (⌘R)

    /// Bumped by "Yenile": the page on screen fetches itself again.
    var refreshToken = 0

    func refresh() {
        let cache = PageCache.shared
        if let top = path.last {
            let key = PageCache.page(top)
            cache.markStale { $0 == key }
        } else if section == .home {
            cache.markStale { $0.hasPrefix("home|") }
        } else if section == .search {
            cache.markStale { $0.hasPrefix("search|") }
        } else if section == .library {
            Task { await engine.loadLibrary() }
        } else if let t = section.browseTarget {
            let key = PageCache.page(t)
            cache.markStale { $0 == key }
        }
        refreshToken += 1
    }
}

/// The song being added to a playlist.
struct PlaylistTarget: Identifiable {
    let videoId: String
    let title: String
    let subtitle: String
    let thumbnail: String?
    var id: String { videoId }
}

enum PlaylistEditorMode: Identifiable {
    /// New playlist, optionally starting with a song.
    case create(firstVideoId: String?)
    case edit(playlistId: String, title: String, description: String, privacy: PlaylistPrivacy)

    var id: String {
        switch self {
        case .create(let v): return "create-\(v ?? "")"
        case .edit(let id, _, _, _): return "edit-\(id)"
        }
    }
}
