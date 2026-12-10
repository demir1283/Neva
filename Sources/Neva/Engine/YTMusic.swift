import Foundation
import SwiftUI
import WebKit
import Observation

enum WebSheetKind: String, Identifiable {
    /// Google sign-in: the only web page the app ever shows, and only while signing in.
    case login
    var id: String { rawValue }
}

enum EngineError: LocalizedError {
    case notReady
    case badResult
    case js(String)

    var errorDescription: String? {
        switch self {
        case .notReady: return M.t("YouTube Music'e bağlanılamadı.", "Couldn't connect to YouTube Music.")
        case .badResult: return M.t("YouTube Music'ten beklenmeyen bir yanıt geldi.", "YouTube Music sent an unexpected answer.")
        case .js(let m): return m
        }
    }
}

/// Ignores whatever JSON value comes back (used for fire-and-forget commands).
struct Ignored: Decodable {
    init(from decoder: Decoder) throws {}
}

/// The app's engine: YouTube Music data, the play queue and audio playback.
///
/// No web page is involved. Data comes from YouTube Music's API through `NativeCore`
/// (a bare JavaScriptCore context + URLSession); audio is the account's own stream,
/// played untouched by `AudioPlayer` (AVPlayer).
@MainActor
@Observable
final class YTMusic {
    static let shared = YTMusic()

    static let homeURL = URL(string: "https://music.youtube.com/")!
    static let loginURL = URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F")!
    static let userAgent = YTAuth.userAgent

    @ObservationIgnored private var core: NativeCore?

    @ObservationIgnored private var booting = false
    @ObservationIgnored private var visitorData: String?
    @ObservationIgnored private var playerJS: URL?
    @ObservationIgnored private var playerSts: Int?
    /// The search field's latest suggestions, by text (in memory; reset with the account).
    @ObservationIgnored private var suggestionCache: [String: SearchSuggestions] = [:]
    @ObservationIgnored private var suggestionOrder: [String] = []

    // Connection
    private(set) var isReady = false
    private(set) var booted = false
    private(set) var loggedIn = false
    private(set) var avatarURL: String?
    /// Bumped once the account, its library and its name are in place (at launch and after
    /// signing in or out). Pages that depend on the account load when it changes, and not
    /// before: 0 means not ready yet.
    private(set) var sessionID = 0
    private(set) var loadError: String?
    private(set) var account: AccountInfo?
    /// The Google sign-in sheet.
    var webSheet: WebSheetKind?

    // Player: kept by PlaybackController (observed on its own); these read through to it.
    let playback: PlaybackController
    var track: TrackInfo? { playback.track }
    var isPlaying: Bool { playback.isPlaying }
    var isLoading: Bool { playback.isLoading }
    /// Kept for the views; audio-only playback never has video frames.
    var hasVideo: Bool { playback.hasVideo }
    var likeStatus: LikeStatus { playback.likeStatus }
    var repeatMode: RepeatMode { playback.repeatMode }
    var position: Double { playback.position }
    var positionDate: Date { playback.positionDate }
    var queue: [QueueEntry] { playback.queue }
    var trackMeta: TrackMetaState? { playback.trackMeta }
    var streamInfo: String { playback.streamInfo }
    /// Whether anything comes after the current song (for "Sırayı Boşalt").
    var hasUpcoming: Bool { playback.hasUpcoming }
    var currentArtists: [ArtistRef] { playback.currentArtists }
    var currentAlbumId: String? { playback.currentAlbumId }
    /// Volume, mute and the sleep timer live in AudioSettings (observed on its own); these
    /// read through to it.
    var volume: Double { audioSettings.volume }
    var muted: Bool { audioSettings.muted }

    // Library: kept by LibraryStore, which is observed on its own. These read through to
    // it, so a view reading `engine.library` follows the store's changes.
    let libraryStore: LibraryStore
    /// The listening of the songs played (YouTube's history, the app's own); observed on
    /// its own, `listenCount` reads through to it.
    let listenTracker: ListenTracker
    /// The listener's sound settings: volume, mute, sleep timer, crossfade, leveling.
    let audioSettings: AudioSettings
    var library: LibraryData { libraryStore.library }
    var libraryLoading: Bool { libraryStore.loading }
    /// Lists whose later pages are still coming in.
    var libraryPaging: Set<LibraryFilter> { libraryStore.paging }
    /// The order each list is shown in (saved per list).
    var librarySorts: [LibraryFilter: LibrarySort] { libraryStore.sorts }
    /// Which library playlist holds which song (see LibraryStore).
    var playlistIndex: [String: IndexedPlaylist] { libraryStore.playlistIndex }

    private init() {
        libraryStore = LibraryStore()
        listenTracker = ListenTracker()
        audioSettings = AudioSettings()
        playback = PlaybackController(listenTracker: listenTracker, audioSettings: audioSettings)
        libraryStore.source = self
        listenTracker.source = self
        audioSettings.host = playback
        playback.source = self
        Task { await self.boot(syncFromSignIn: false) }
    }

    // MARK: - Start-up

    /// `syncFromSignIn`: copy the cookies of a sign-in that just happened in the sheet.
    private func boot(syncFromSignIn: Bool) async {
        guard !booting else { return }
        booting = true
        defer { booting = false }
        loadError = nil
        if !booted { EngineLog.reset() }
        EngineLog.write("Başlangıç: istek")
        // Each stage's time since the start, in the log (Açılış: …).
        let started = ContinuousClock.now
        if core == nil { core = NativeCore() }
        guard let core else {
            loadError = M.t("JavaScript motoru başlatılamadı.", "The JavaScript engine couldn't start.")
            return
        }

        // Only touches WebKit's cookie store right after signing in (or for a first
        // migration); normally the app's own cookie storage is used.
        await YTAuth.syncCookies(force: syncFromSignIn)
        EngineLog.write("Açılış: çerezler \(EngineLog.ms(since: started))")
        let html: String
        do {
            html = try await core.fetchText(Self.homeURL)
            EngineLog.write("Açılış: YouTube Music sayfası \(EngineLog.ms(since: started))")
        } catch {
            EngineLog.write("Başlangıç: ana sayfa alınamadı — \(error.localizedDescription)")
            loadError = error.localizedDescription
            return
        }
        let args: [String: Any] = [
            "html": html,
            "hasAuth": YTAuth.hasAuthCookies,
            "lang": Locale.current.language.languageCode?.identifier ?? "en",
            "region": Locale.current.region?.identifier ?? "US",
            // YouTube's own texts (row titles, "Videos", dates) in the app's language, so the
            // two never mix (a Turkish Mac with an English YouTube account, say).
            "forceLang": M.turkish ? "tr" : "en",
            "ui": M.turkish ? "tr" : "en",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: args),
              let json = try? await core.call("bootstrap", argsJSON: String(decoding: data, as: UTF8.self)),
              let info = try? JSONDecoder().decode(BootInfo.self, from: Data(json.utf8)) else {
            EngineLog.write("Başlangıç: yapılandırma okunamadı")
            loadError = M.t("YouTube Music yapılandırması okunamadı.", "YouTube Music's configuration couldn't be read.")
            return
        }
        EngineLog.write("Açılış: yapılandırma \(EngineLog.ms(since: started))")
        visitorData = info.visitorData
        playerSts = info.sts
        playerJS = info.playerJs.flatMap { SigSolver.canonicalPlayerURL($0) }
        if playerJS == nil, let api = try? await core.fetchText(URL(string: "https://www.youtube.com/iframe_api")!),
           let r = api.range(of: #"player\\?/[0-9a-fA-F]{8}\\?/"#, options: .regularExpression) {
            let id = api[r].filter { $0.isHexDigit }.suffix(8)
            playerJS = URL(string: "https://www.youtube.com/s/player/\(id)/player_ias.vflset/en_US/base.js")
        }
        EngineLog.write("Başlangıç: giriş=\(info.loggedIn) yapılandırma=\(info.parsed) kanal hesabı=\(info.channelAccount.map { $0 ? "var" : "yok" } ?? "?") oynatıcı=\(playerJS.map { SigSolver.playerID($0) } ?? "yok")")
        if let playerJS {
            // Get the stream solver ready before the first song is played.
            Task.detached(priority: .utility) {
                do { try await SigSolver.shared.prepare(playerURL: playerJS) }
                catch { EngineLog.write("Çözücü hazırlanamadı: \(error.localizedDescription)") }
            }
        }
        loggedIn = info.loggedIn
        isReady = true
        booted = true
        if loggedIn {
            // The account's name (the home page's "… için derlendi") before the pages load.
            // The library comes in behind them: the home page waits for its first pages only
            // where it uses them (libraryReady), its later pages wait a little longer
            // (LibraryStore.loadAll) so as not to take the connection from the home page.
            account = (try? await call("account", as: AccountInfo?.self)) ?? nil
            avatarURL = account?.photo
            EngineLog.write("Açılış: hesap \(EngineLog.ms(since: started))")
            libraryTask = Task {
                await self.libraryStore.loadAll(pagingAfter: 10)
                EngineLog.write("Açılış: kitaplığın ilk sayfaları \(EngineLog.ms(since: started))")
            }
            musicChannels = MusicChannels.load(for: MusicChannels.owner(of: account?.handle))
            // Which playlist holds which song: reads every playlist, so it waits until the
            // home page and the first song have had the connection to themselves.
            Task {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await rebuildPlaylistIndex()
            }
        } else {
            libraryTask = nil
            libraryStore.clear()
            account = nil
            avatarURL = nil
            musicChannels = MusicChannels()
        }
        // Only now do the account's pages load: once, with everything they need. Pages
        // kept from the previous account (or from before signing in) go, and so does what
        // was being looked up for it.
        PageCache.shared.clear()
        NewReleases.reset()
        suggestionCache = [:]
        suggestionOrder = []
        sessionID += 1
        EngineLog.write("Açılış: oturum hazır \(EngineLog.ms(since: started))")
        // The last song comes back to the player bar a moment later, behind the home page's
        // first requests; not if something was started meanwhile (restoreLastSession), nor
        // for an earlier session.
        let session = sessionID
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.sessionID == session else { return }
            await RequestGate.Priority.$forced.withValue(.normal) { await self.playback.restoreLastSession() }
        }
    }

    /// The library's first pages read (or given up on) for this session.
    @ObservationIgnored private var libraryTask: Task<Void, Never>?

    /// Waits until the library's lists have their first pages (at once when signed out).
    func libraryReady() async {
        await libraryTask?.value
    }

    private func wait(timeout: TimeInterval = 30, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { throw EngineError.notReady }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: - Commands

    func call<T: Decodable>(_ name: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let argsJSON = try bridgeArguments(args)
        try await wait { self.booted }
        guard let core else { throw EngineError.notReady }
        do {
            // Background commands (and anything run inside `Priority.$forced` set to
            // `.normal`) wait behind what the listener is waiting for (RequestGate).
            let priority = RequestGate.Priority.forced ?? .of(command: name)
            return try await core.decoded(name, argsJSON: argsJSON, priority: priority, as: T.self)
        } catch {
            EngineLog.write("Veri hatası (\(name)): \(error.localizedDescription)")
            throw error
        }
    }

    // MARK: - Sound settings (AudioSettings)

    var sleepTimer: AudioSettings.SleepTimer { audioSettings.sleepTimer }
    /// The length picked, while a timed sleep timer runs (the panel marks it).
    var sleepMinutes: Int? { audioSettings.sleepMinutes }
    func sleep(after minutes: Int) { audioSettings.sleep(after: minutes) }
    func sleepAtEndOfSong() { audioSettings.sleepAtEndOfSong() }
    func cancelSleep() { audioSettings.cancelSleep() }
    func crossfadeChanged() { audioSettings.crossfadeChanged() }
    func levelingChanged() { audioSettings.levelingChanged() }
    func setVolume(_ v: Double) { audioSettings.setVolume(v) }
    func toggleMute() { audioSettings.toggleMute() }

    // MARK: - Playing (PlaybackController)

    /// Smoothly interpolated playback position for the progress bar.
    func position(at date: Date) -> Double { playback.position(at: date) }
    func play(endpoint: String, context: String? = nil, seed: MediaItem? = nil) {
        playback.play(endpoint: endpoint, context: context, seed: seed)
    }
    func togglePlay() { playback.togglePlay() }
    func next() { playback.next() }
    func previous() { playback.previous() }
    func seek(to t: Double) { playback.seek(to: t) }
    func like() { playback.like() }
    func dislike() { playback.dislike() }
    /// Rate any song (from a list's menu), not only the one playing.
    func rate(videoId: String, status: LikeStatus) { playback.rate(videoId: videoId, status: status) }
    func isDisliked(_ videoId: String?) -> Bool { playback.isDisliked(videoId) }
    func queueRows(endpoint: String, single videoId: String? = nil) async -> [QueueEntry] {
        await playback.queueRows(endpoint: endpoint, single: videoId)
    }
    func enqueue(_ rows: [QueueEntry], next: Bool) { playback.enqueue(rows, next: next) }
    func removeFromQueue(index: Int) { playback.removeFromQueue(index: index) }
    func clearUpcoming() { playback.clearUpcoming() }
    func shuffle() { playback.shuffle() }
    func cycleRepeat() { playback.cycleRepeat() }
    func playQueue(index: Int) { playback.playQueue(index: index) }
    func remoteSetPlaying(_ wantPlaying: Bool?) { playback.remoteSetPlaying(wantPlaying) }
    func remoteNext() { playback.remoteNext() }
    func remotePrevious() { playback.remotePrevious() }
    /// Called when the app quits.
    func saveSessionNow() { playback.saveSessionNow() }
    /// The app is quitting: note the play in progress, save where it was.
    func prepareToQuit() { playback.prepareToQuit() }
    /// Quitting: the sound fades out first; `done` follows (the app waits for it).
    func fadeOutForQuit(then done: @escaping () -> Void) { playback.fadeOutForQuit(then: done) }
    /// Reads Liked Music's songs (with the playlists' index, LibraryStore.rebuildIndex).
    func refreshLikedIndex() async { await playback.refreshLikedIndex() }

    /// A song's or video's artists and album as YouTube Music knows them (one request).
    func lookUpTrack(_ videoId: String) async -> TrackMeta? {
        try? await call("trackMeta", ["videoId": videoId], as: TrackMeta.self)
    }

    /// Lets the script engine free the pages it has read (LibraryStore, while indexing).
    func releaseScriptMemory() {
        core?.collectGarbage()
    }

    /// What playback needs for the account's own stream (PlaybackSource).
    var streamRoute: StreamRoute {
        StreamRoute(bridge: core, playerJS: playerJS, sts: playerSts, visitorData: visitorData)
    }

    // MARK: - Playlists

    /// Playlists a song can be added to: all of mine (from the index), plus any YouTube
    /// offers that the index doesn't know yet. `contains` comes from the index.
    func playlistOptions(for videoId: String, title: String = "", artist: String = "") async throws -> [PlaylistOption] {
        let inside = Set(playlists(containing: videoId, title: title, artist: artist).map(\.id))
        var out = ownPlaylists.map {
            PlaylistOption(playlistId: $0.id, title: $0.title, thumbnail: $0.thumbnail,
                           contains: inside.contains($0.id), privacy: nil)
        }
        let known = Set(out.map(\.playlistId))
        if let extra = try? await call("addToPlaylistOptions", ["videoId": videoId], as: [PlaylistOption].self) {
            if out.isEmpty && extra.isEmpty { throw EngineError.js(M.t("Çalma listesi bulunamadı.", "Playlist not found.")) }
            out.append(contentsOf: extra.filter { !known.contains($0.playlistId) })
        } else if out.isEmpty {
            throw EngineError.js(M.t("Çalma listeleri alınamadı.", "Playlists couldn't be loaded."))
        }
        return out
    }

    func addToPlaylist(_ playlistId: String, videoId: String) async throws {
        _ = try await call("addToPlaylist", ["playlistId": playlistId, "videoId": videoId], as: Ignored.self)
        let key = track.flatMap { t in t.videoId == videoId ? IndexedPlaylist.key(title: t.title, artist: t.artist) : nil }
        libraryStore.indexAdd(playlistId, videoId: videoId, key: key)
        playlistsChanged(reindex: playlistIndex[playlistId] == nil)
    }

    /// Subscribes to / unsubscribes from an artist's channel (YouTube Music's "Abone ol").
    /// The library's artist list (subscriptions) is refreshed afterwards.
    func setSubscribed(_ on: Bool, channelId: String, params: String?) async throws {
        var args: [String: Any] = ["channelId": channelId, "on": on]
        if let params { args["params"] = params }
        _ = try await call("subscribe", args, as: Ignored.self)
        EngineLog.write(on ? "Abone olundu: \(channelId)" : "Abonelik iptal: \(channelId)")
        // The home page (favourite artists, stations, new releases) and the artist's page.
        PageCache.shared.markStale { $0.hasPrefix("home|") }
        PageCache.shared.forget { $0.hasPrefix("page|\(channelId)|") }
        // Unsubscribed: the artist just leaves the list. Reading the list again right after
        // can come back empty while YouTube catches up, so only a new artist is read for.
        if on {
            Task { await libraryStore.load(.artists) }
        } else {
            libraryStore.removeArtist(channelId)
        }
    }

    // MARK: - Keeping things in the library (LibraryStore)

    func inLibrary(_ item: MediaItem) -> Bool { libraryStore.contains(item) }

    /// Whether the menu can add the item to the library or take it out (LibraryStore).
    func canKeepInLibrary(_ item: MediaItem) -> Bool { libraryStore.canKeep(item) }

    /// Adds the item to the library or takes it out (an artist: subscribe / unsubscribe).
    @discardableResult
    func setInLibrary(_ item: MediaItem, _ on: Bool) async -> Bool { await libraryStore.set(item, on) }

    /// Where a YouTube link the app doesn't read itself leads (handles, podcast addresses).
    func resolveLink(_ url: String) async -> LinkRoute? {
        do {
            return try await call("resolveLink", ["url": url], as: ResolvedLink.self).route
        } catch {
            EngineLog.write("Bağlantı çözülemedi (\(url)): \(error.localizedDescription)")
            return nil
        }
    }

    /// Albums a playlist's page left out (its music videos'), read from its play queue.
    func albumsFor(playlistId: String, videoIds: [String]) async -> [String: AlbumRef] {
        (try? await call("albumsFor", ["playlistId": playlistId, "videoIds": videoIds], as: [String: AlbumRef].self)) ?? [:]
    }

    /// Play counts a playlist's page left out, read from the same list on YouTube.
    /// `albumId`: the album page asking, whose own rows have no count to give.
    func playCounts(playlistId: String, videoIds: [String], albumId: String? = nil) async -> [String: String] {
        (try? await call("playCounts", ["playlistId": playlistId, "videoIds": videoIds, "albumId": albumId ?? ""],
                         as: [String: String].self)) ?? [:]
    }

    /// Lengths a list's page left out (podcast episodes), read from its play queue.
    func lengths(playlistId: String, videoIds: [String]) async -> [String: String] {
        (try? await call("lengths", ["playlistId": playlistId, "videoIds": videoIds], as: [String: String].self)) ?? [:]
    }

    func removeFromPlaylist(_ playlistId: String, videoId: String, setVideoId: String) async throws {
        _ = try await call("removeFromPlaylist", ["playlistId": playlistId, "videoId": videoId, "setVideoId": setVideoId],
                           as: Ignored.self)
        playlistsChanged()
    }

    func movePlaylistItem(_ playlistId: String, setVideoId: String, before: String?) async throws {
        _ = try await call("movePlaylistItem", ["playlistId": playlistId, "setVideoId": setVideoId,
                                                "beforeSetVideoId": before ?? ""], as: Ignored.self)
        playlistsChanged()
    }

    @discardableResult
    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String] = []) async throws -> String {
        let id: String = try await call("createPlaylist", ["title": title, "description": description,
                                                           "privacy": privacy.rawValue, "videoIds": videoIds])
        playlistsChanged()
        return id
    }

    func updatePlaylist(_ playlistId: String, title: String, description: String, privacy: PlaylistPrivacy) async throws {
        _ = try await call("updatePlaylist", ["playlistId": playlistId, "title": title, "description": description,
                                              "privacy": privacy.rawValue], as: Ignored.self)
        playlistsChanged()
    }

    func deletePlaylist(_ playlistId: String) async throws {
        _ = try await call("deletePlaylist", ["playlistId": playlistId], as: Ignored.self)
        playlistsChanged()
    }

    /// Bumped after any playlist change: open playlist pages reload, the sidebar refreshes.
    private(set) var playlistRevision = 0

    /// Songs heard properly since launch (ListenTracker): the home page is rebuilt every
    /// few of them.
    var listenCount: Int { listenTracker.listenCount }

    // MARK: - Which of my playlists contain a song? (LibraryStore)

    private var ownPlaylists: [IndexedPlaylist] { libraryStore.ownPlaylists }

    func playlists(containing videoId: String, title: String, artist: String) -> [IndexedPlaylist] {
        libraryStore.playlists(containing: videoId, title: title, artist: artist)
    }

    /// Titles of my playlists that contain the current song (player bar indicator).
    var savedIn: [String] {
        guard let t = track else { return [] }
        return playlists(containing: t.videoId, title: t.title, artist: t.artist).map(\.title)
    }

    func rebuildPlaylistIndex() async {
        await libraryStore.rebuildIndex()
    }

    private func playlistsChanged(reindex: Bool = true) {
        PageCache.shared.markStale { $0.hasPrefix("page|VL") || $0.hasPrefix("page|FEmusic_li") }
        playlistRevision += 1
        Task {
            await loadLibrary()
            await libraryPagesDone()
            if reindex { await rebuildPlaylistIndex() }
        }
    }

    // MARK: - Data

    func home(params: String?, browseId: String? = nil) async throws -> BrowsePage {
        try await call("home", ["params": params ?? "", "browseId": browseId ?? ""])
    }

    /// Regular YouTube's home feed (music only when YouTube offers that filter).
    func youtubeHome() async throws -> YouTubeFeed {
        try await call("ytHome")
    }

    /// Latest uploads of the channels the account follows, newest first. Shared for 5
    /// minutes by the home page, the new releases page and the bell (one request at a time);
    /// when YouTube answers with nothing, the last good feed stands in.
    func youtubeSubscriptions() async throws -> YouTubeFeed {
        if let kept = subscriptionFeed, Date().timeIntervalSince(kept.at) < 5 * 60 { return kept.feed }
        if let running = subscriptionTask { return try await running.value }
        let task = Task { () throws -> YouTubeFeed in try await call("ytSubscriptions") }
        subscriptionTask = task
        defer { subscriptionTask = nil }
        do {
            let feed = try await task.value
            if !feed.items.isEmpty {
                subscriptionFeed = (feed, Date())
                return feed
            }
            EngineLog.write("Abonelik akışı boş geldi (\(feed.summary ?? "?"))"
                            + (subscriptionFeed != nil ? "; öncekiyle devam" : ""))
            return subscriptionFeed?.feed ?? feed
        } catch {
            EngineLog.write("Abonelik akışı alınamadı: \(error.localizedDescription)"
                            + (subscriptionFeed != nil ? "; öncekiyle devam" : ""))
            if let kept = subscriptionFeed { return kept.feed }
            throw error
        }
    }

    @ObservationIgnored private var subscriptionFeed: (feed: YouTubeFeed, at: Date)?
    @ObservationIgnored private var subscriptionTask: Task<YouTubeFeed, Error>?

    /// The account's YouTube notifications (the bell) of the last `days` days, newest
    /// first. Read only: nothing is marked as seen or read on YouTube.
    func youtubeNotifications(days: Int) async throws -> NotificationFeed {
        try await call("ytNotifications", ["days": days])
    }

    /// Whether a channel is a music channel (artist, label, festival): kept a week for the
    /// account (MusicChannels), so the bell doesn't look its channels up on every start.
    @ObservationIgnored var musicChannels = MusicChannels()

    /// A video's channel and category (one request).
    func youtubeVideoInfo(_ videoId: String) async -> YouTubeVideoInfo? {
        try? await call("ytVideoInfo", ["videoId": videoId])
    }

    /// The day an album or single came out (its first song's publish date), if YouTube says.
    func releaseDate(_ browseId: String) async -> Date? {
        guard let text = (try? await call("releaseDate", ["browseId": browseId], as: String?.self)) ?? nil else { return nil }
        return Inbox.day(text)
    }

    /// Regular YouTube search (`long`: only videos over 20 minutes).
    func youtubeSearch(_ query: String, long: Bool) async throws -> YouTubeFeed {
        try await call("ytSearch", ["query": query, "long": long])
    }

    /// Suggestions for the search field. The last 20 texts' are kept in memory, so deleting
    /// back over what was typed asks for nothing again.
    func searchSuggestions(_ query: String) async throws -> SearchSuggestions {
        let key = query.lowercased()
        if let kept = suggestionCache[key] { return kept }
        let found: SearchSuggestions = try await call("searchSuggestions", ["query": query])
        suggestionCache[key] = found
        suggestionOrder.removeAll { $0 == key }
        suggestionOrder.append(key)
        while suggestionOrder.count > 20 { suggestionCache[suggestionOrder.removeFirst()] = nil }
        return found
    }

    /// Artists the account is subscribed to: the library's list. At start-up it waits for
    /// the library's first pages (libraryReady) instead of reading the same list again page
    /// by page; asked for on its own only when the library has none (not loaded, or failed).
    /// Asking each time cost a request per page and, when YouTube limited requests (429),
    /// left the pages without your artists.
    func subscribedArtists() async throws -> [MediaItem] {
        if library.artists.isEmpty { await libraryReady() }
        if !library.artists.isEmpty { return library.artists }
        return try await call("subscriptions")
    }

    /// A page as YouTube Music shows it in another country (`region` nil: the account's own).
    func browse(_ browseId: String, params: String?, region: String?) async throws -> BrowsePage {
        guard let region else { return try await browse(browseId, params: params) }
        return try await call("browseIn", ["browseId": browseId, "params": params ?? "", "gl": region])
    }

    /// YouTube Music's charts for the whole world.
    func globalCharts() async throws -> BrowsePage {
        try await call("globalCharts")
    }

    /// A mood or genre's covers: its top lists' pictures, the first one being its own
    /// (empty when it can't be read).
    func categoryCovers(browseId: String, params: String?) async -> [String] {
        (try? await call("categoryCovers", ["browseId": browseId, "params": params ?? ""], as: [String].self)) ?? []
    }

    /// Channels' own square pictures (their avatars on regular YouTube), by channel id;
    /// kept in memory while the app runs. Channels without one are left out.
    /// `retry`: channels YouTube turned away are asked once more, a moment later (the home
    /// page doesn't wait for that: they're asked again on its next build).
    func channelPhotos(_ ids: [String], retry: Bool = true) async -> [String: String] {
        let missing = Array(Set(ids.filter { $0.hasPrefix("UC") && channelPhotoCache[$0] == nil }))
        // The script reads 30 channels per call: the rest in further calls, side by side.
        var results = await readChannelPhotos(missing)
        // Channels that couldn't be read (YouTube now and then turns away a burst of them):
        // once more, a moment later.
        let read = Set(results.flatMap(\.keys))
        let unread = missing.filter { !read.contains($0) }
        if retry, !unread.isEmpty {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let again = await readChannelPhotos(unread)
            let readAgain = again.reduce(0) { $0 + $1.count }
            EngineLog.write("Kanal fotoğrafları yeniden denendi: \(unread.count) kanal, \(readAgain) okundu")
            results += again
        }
        // Only the channels actually read are kept ("" for one without a picture); one
        // left out (a request that failed, or past the 30) is asked again next time.
        for found in results {
            for (id, url) in found { channelPhotoCache[id] = url ?? "" }
        }
        if !missing.isEmpty {
            let read = results.reduce(0) { $0 + $1.count }
            let pictures = results.reduce(0) { $0 + $1.values.filter { $0 != nil }.count }
            EngineLog.write("Kanal fotoğrafları: \(missing.count) istendi, \(read) okundu, \(pictures) fotoğraf")
        }
        return ids.reduce(into: [:]) { out, id in
            if let url = channelPhotoCache[id], !url.isEmpty { out[id] = url }
        }
    }

    /// Channels' pictures, 30 per call, the calls side by side. What the script couldn't read
    /// is left out, and why is written to the log.
    private func readChannelPhotos(_ ids: [String]) async -> [[String: String?]] {
        let batches = stride(from: 0, to: ids.count, by: 30).map { Array(ids[$0..<min($0 + 30, ids.count)]) }
        return await withTaskGroup(of: [String: String?].self) { group in
            for batch in batches {
                group.addTask {
                    do {
                        var found = try await self.call("channelPhotos", ["ids": batch], as: [String: String?].self)
                        if let why = found.removeValue(forKey: "_why") ?? nil {
                            EngineLog.write("Kanal fotoğrafı okunamadı: \(why)")
                        }
                        return found
                    } catch {
                        EngineLog.write("Kanal fotoğrafları alınamadı (\(batch.count)): \(error.localizedDescription)")
                        return [:]
                    }
                }
            }
            var all: [[String: String?]] = []
            for await r in group { all.append(r) }
            return all
        }
    }

    /// "" for a channel looked up without a picture (so it isn't asked again).
    @ObservationIgnored private var channelPhotoCache: [String: String] = [:]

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
                                secondSubtitle: M.t("\(items.count) şarkı", M.count(items.count, "song", "songs")), strapline: "",
                                description: "", thumbnail: target.cover, strapThumb: nil, subscribers: "",
                                play: endpoint, shuffle: nil, radio: nil, artists: [])
        let list = Shelf(id: "mix-songs", title: "", strapline: nil, layout: .list, items: items,
                         more: nil, continuation: nil, top: nil)
        return BrowsePage(header: header, chips: [], sections: [list], continuation: nil)
    }

    func browse(_ browseId: String, params: String?) async throws -> BrowsePage {
        var args: [String: Any] = ["browseId": browseId]
        if let params { args["params"] = params }
        return try await call("browse", args)
    }

    func more(_ token: String) async throws -> MoreResult {
        try await call("more", ["token": token])
    }

    func search(_ query: String, params: String?) async throws -> BrowsePage {
        var args: [String: Any] = ["query": query]
        if let params { args["params"] = params }
        return try await call("search", args)
    }

    func searchMore(_ token: String) async throws -> MoreResult {
        try await call("searchMore", ["token": token])
    }

    /// A long video's set list (its chapters, description or comments), kept while the app runs.
    func tracklist(videoId: String, duration: Double) async -> Setlist? {
        if let kept = setlistCache[videoId] { return kept }
        do {
            let found = try await call("tracklist", ["videoId": videoId, "duration": duration], as: Setlist.self)
            setlistCache[videoId] = found
            let looked = found.why.map { " (" + $0 + ")" } ?? ""
            EngineLog.write("Set listesi \(videoId): \(found.entries.count) parça, kaynak \(found.source ?? "yok")\(looked)")
            return found
        } catch {
            EngineLog.write("Set listesi alınamadı \(videoId): \(error.localizedDescription)")
            return nil
        }
    }
    @ObservationIgnored private var setlistCache: [String: Setlist] = [:]

    func lyrics(videoId: String) async throws -> LyricsData {
        try await call("lyrics", ["videoId": videoId])
    }

    /// Every library list: waits for the first pages; the rest come in behind them.
    func loadLibrary() async {
        await libraryStore.loadAll()
    }

    /// Waits until every library list has been read to the end (or given up on).
    func libraryPagesDone() async {
        await libraryStore.pagesDone()
    }

    /// Shows `list` in `sort` (LibraryStore).
    func sortLibrary(_ list: LibraryFilter, _ sort: LibrarySort) {
        libraryStore.sort(list, sort)
    }

    // MARK: - Account

    func showLogin() {
        webSheet = .login
    }

    /// Called by the sign-in sheet once Google has redirected back to YouTube Music.
    func loginFinished() {
        webSheet = nil
        // The sign-in page's cache/storage isn't needed once the cookies are copied.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            StorageCleanup.clearWebCaches()
        }
        Task { await boot(syncFromSignIn: true) }
    }

    func signOut() {
        YTAuth.clearCookies()
        MusicChannels.forget()
        // Also clear the sign-in sheet's own cookies, so the next sign-in starts fresh.
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let targets = records.filter { $0.displayName.contains("google") || $0.displayName.contains("youtube") }
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: targets) {
                Task { @MainActor in YTMusic.shared.reloadHome() }
            }
        }
    }

    /// Re-reads the sign-in state and reloads everything.
    func reloadHome() {
        Task { await boot(syncFromSignIn: false) }
    }
}

extension YTMusic: LibrarySource {}
extension YTMusic: PlaybackSource {}
