import Foundation
import Observation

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
final class YTMusic: HomePageSource {
    static let shared = YTMusic()

    static let homeURL = SessionManager.homeURL
    static let loginURL = SessionManager.loginURL
    static let userAgent = SessionManager.userAgent

    private let session = SessionManager()
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.warning, .critical], queue: .main
    )
    var accountEpoch: Int { session.accountEpoch }
    var accountTask: AccountTask { AccountTask { [session] in session.accountEpoch } }
    var sessionID: Int { session.sessionID }
    var booted: Bool { session.booted }
    var isReady: Bool { session.booted }
    var loggedIn: Bool { session.loggedIn }
    var account: AccountInfo? { session.account }
    var avatarURL: String? { session.account?.photo }
    var loadError: String? { session.loadError }
    var webSheet: WebSheetKind? {
        get { session.webSheet }
        set { session.webSheet = newValue }
    }

    /// Old listening history or hidden content without a known owner is on this Mac:
    /// the window asks whether it belongs to this account (AccountScope).
    var asksAboutLegacyData = false

    let catalog: CatalogStore
    /// Whether a channel is a music channel (artist, label, festival): kept a week for the
    /// account (MusicChannels), so the bell doesn't look its channels up on every start.
    @ObservationIgnored var musicChannels = MusicChannels()

    // Player: kept by PlaybackController (observed on its own); these read through to it.
    let ratings: RatingStore
    var hiddenContent: HiddenContentStore { ratings.hidden }
    let playback: PlaybackController
    var track: TrackInfo? { playback.track }
    func isCurrentTrack(_ videoID: String?) -> Bool { playback.isCurrentTrack(videoID) }
    var isPlaying: Bool { playback.isPlaying }
    var isLoading: Bool { playback.isLoading }
    /// Kept for the views; audio-only playback never has video frames.
    var hasVideo: Bool { playback.hasVideo }
    var likeStatus: LikeStatus { playback.likeStatus }
    var repeatMode: RepeatMode { playback.repeatMode }
    var position: Double { playback.position }
    var positionDate: Date { playback.positionDate }
    var queue: QueuePanelRows { playback.queue }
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

    // Library and playlist APIs are grouped in YTMusic+Library.
    let libraryStore: LibraryStore
    let categoryArtwork = CategoryCovers()
    /// The listening of the songs played, reported to YouTube's history; observed on its
    /// own, `listenCount` reads through to it.
    let listenTracker: ListenTracker
    /// The listener's sound settings: volume, mute, sleep timer, crossfade, leveling.
    let audioSettings: AudioSettings

    private init() {
        catalog = CatalogStore(source: session)
        libraryStore = LibraryStore()
        listenTracker = ListenTracker(source: session)
        audioSettings = AudioSettings()
        ratings = RatingStore(source: session)
        playback = PlaybackController(source: session, ratings: ratings, listenTracker: listenTracker, audioSettings: audioSettings)
        ratings.delegate = playback
        libraryStore.source = self
        audioSettings.host = playback
        session.delegate = self
        memoryPressure.setEventHandler { [weak self] in
            guard let self else { return }
            let critical = self.memoryPressure.data.contains(.critical)
            PageCache.shared.trimForMemoryPressure(critical: critical)
            self.catalog.trimForMemoryPressure(critical: critical)
            if critical {
                self.playback.discardHistoryIndex()
                ImageLoader.shared.purgeCachedImages()
            }
        }
        memoryPressure.activate()
        AccountScope.pinLegacyOwner()
        RetiredRecords.remove()
        session.reloadHome()
    }

    // MARK: - Session-dependent work

    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    /// The library's first pages read (or given up on) for this session.
    @ObservationIgnored private var libraryTask: Task<Void, Never>?

    /// Waits until the library's lists have their first pages (at once when signed out).
    func libraryReady() async {
        await libraryTask?.value
    }

    func call<T: Decodable>(_ name: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        try await session.call(name, args, as: type)
    }

    // MARK: - Sound settings (AudioSettings)

    var sleepTimer: AudioSettings.SleepTimer { audioSettings.sleepTimer }
    /// The length picked, while a timed sleep timer runs (the panel marks it).
    var sleepMinutes: Int? { audioSettings.sleepMinutes }
    func sleep(after minutes: Int) { audioSettings.sleep(after: minutes) }
    func sleepAtEndOfSong() { audioSettings.sleepAtEndOfSong() }
    func cancelSleep() { audioSettings.cancelSleep() }
    func crossfadeChanged() { audioSettings.crossfadeChanged() }
    func radioCurationChanged() { playback.refreshHistoryIndex() }
    func levelingChanged() { audioSettings.levelingChanged() }
    func setVolume(_ v: Double) { audioSettings.setVolume(v) }
    func toggleMute() { audioSettings.toggleMute() }

    // MARK: - Playing (PlaybackController)

    /// Smoothly interpolated playback position for the progress bar.
    func position(at date: Date) -> Double { playback.position(at: date) }
    func play(endpoint: String, context: String? = nil, seed: MediaItem? = nil, shuffle: Bool = false,
              selectedAt: ContinuousClock.Instant? = nil) {
        playback.play(endpoint: endpoint, context: context, seed: seed, shuffle: shuffle, selectedAt: selectedAt)
    }
    func togglePlay() { playback.togglePlay() }
    func next() { playback.next() }
    func previous() { playback.previous() }
    func seek(to t: Double) { playback.seek(to: t) }
    func like() { playback.like() }
    func dislike() { playback.dislike() }
    /// Rate any song (from a list's menu), not only the one playing.
    func rate(videoId: String, status: LikeStatus, confirmed: (() -> Void)? = nil) {
        playback.rate(videoId: videoId, status: status, confirmed: confirmed)
    }
    func isDisliked(_ videoId: String?) -> Bool { ratings.isDisliked(videoId) }
    var queueGeneration: Int { playback.queueGeneration }
    func queueRows(endpoint: String, single videoId: String? = nil) async -> [QueueEntry] {
        await playback.queueRows(endpoint: endpoint, single: videoId)
    }
    func enqueue(_ rows: [QueueEntry], next: Bool) { playback.enqueue(rows, next: next) }
    func removeFromQueue(rowKey: UInt64) { playback.removeFromQueue(rowKey: rowKey) }
    func clearUpcoming() { playback.clearUpcoming() }
    func shuffle() { playback.shuffle() }
    func cycleRepeat() { playback.cycleRepeat() }
    func playQueue(rowKey: UInt64) { playback.playQueue(rowKey: rowKey) }
    func remoteSetPlaying(_ wantPlaying: Bool?) { playback.remoteSetPlaying(wantPlaying) }
    func remoteNext() { playback.remoteNext() }
    func remotePrevious() { playback.remotePrevious() }
    /// Called when the app quits.
    func saveSessionNow() { playback.saveSessionNow() }
    /// The app is quitting: note the play in progress, save where it was.
    func prepareToQuit() {
        playback.prepareToQuit()
        ContentPreferenceStore.flush()
    }
    /// Quitting: the sound fades out first; `done` follows (the app waits for it).
    func fadeOutForQuit(then done: @escaping () -> Void) { playback.fadeOutForQuit(then: done) }
    /// Reads Liked Music's songs (with the playlists' index, LibraryStore.rebuildIndex).
    func refreshLikedIndex() async { await ratings.refreshLikedIndex() }

    /// A song's or video's artists and album as YouTube Music knows them (one request).
    func lookUpTrack(_ videoId: String) async -> TrackMeta? {
        try? await call("trackMeta", ["videoId": videoId], as: TrackMeta.self)
    }

    func releaseScriptMemory() { session.releaseScriptMemory() }

    /// Songs heard properly since launch (ListenTracker): the home page is rebuilt every
    /// few of them.
    var listenCount: Int { listenTracker.listenCount }

    /// Where a YouTube link the app doesn't read itself leads (handles, podcast addresses).
    func resolveLink(_ url: String) async -> LinkRoute? {
        do {
            return try await call("resolveLink", ["url": url], as: ResolvedLink.self).route
        } catch {
            EngineLog.write("Bağlantı çözülemedi (\(url)): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Account

    func showLogin() { session.showLogin() }
    func loginFinished() { session.loginFinished() }
    func signOut() { session.signOut() }
    func reloadHome() { session.reloadHome() }
}

extension YTMusic: SessionDelegate {
    func sessionDidReset(signingOut: Bool) {
        indexTask?.cancel()
        indexTask = nil
        restoreTask?.cancel()
        restoreTask = nil
        libraryTask?.cancel()
        libraryTask = nil
        asksAboutLegacyData = false
        libraryStore.clear()
        catalog.clear()
        musicChannels = MusicChannels()
        ratings.resetAccount()
        playback.resetAccount()
        Inbox.shared.activate(.pending)
        ReleaseCheck.shared.activate(.pending)
        NewReleases.reset()
        PageCache.shared.clear()
        categoryArtwork.clear()
        ImageLoader.shared.clear()
        if signingOut { MusicChannels.forget() }
    }

    func restorePreferences(for scope: AccountScope) async throws {
        do { try await hiddenContent.activate(scope) }
        catch { try await hiddenContent.recover(scope, after: error) }
    }

    func declineLegacyData() {
        asksAboutLegacyData = false
        session.scope.declineLegacyData()
        EngineLog.write("Eski kayıtlar: bu hesabın değil")
    }

    /// Joins the old records to this account's. The owner is noted last, so whatever stops
    /// it on the way, the next start asks again and goes on from there.
    func claimLegacyData() async -> Bool {
        asksAboutLegacyData = false
        let account = accountTask
        let scope = session.scope
        do {
            try await hiddenContent.claimLegacy()
            guard account.isCurrent else { return false }
        } catch {
            EngineLog.write("Eski kayıtlar eklenemedi: \(error)")
            return false
        }
        scope.claimLegacyOwnership()
        playback.claimLegacySession(scope)
        // Read their (now moved) preferences again.
        Inbox.shared.activate(.pending)
        Inbox.shared.activate(scope)
        ReleaseCheck.shared.activate(.pending)
        ReleaseCheck.shared.activate(scope)
        EngineLog.write("Eski kayıtlar bu hesaba eklendi")
        return true
    }

    func sessionDidStart(started: ContinuousClock.Instant) {
        let scope = session.scope
        scope.migratePreferences()
        playback.activateSession(scope)
        Inbox.shared.activate(scope)
        ReleaseCheck.shared.activate(scope)
        asksAboutLegacyData = scope.canClaimLegacyData()
        let epoch = accountEpoch
        libraryTask?.cancel()
        indexTask?.cancel()
        restoreTask?.cancel()
        if loggedIn {
            libraryTask = Task {
                guard epoch == accountEpoch, !Task.isCancelled else { return }
                await self.libraryStore.loadAll(pagingAfter: 10)
                EngineLog.write("Açılış: kitaplığın ilk sayfaları \(EngineLog.ms(since: started))")
            }
            musicChannels = MusicChannels.load(for: scope)
            // Which playlist holds which song: reads every playlist, so it waits until the
            // home page and the first song have had the connection to themselves.
            indexTask = Task {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, epoch == accountEpoch else { return }
                await libraryStore.rebuildIndex()
            }
        } else {
            libraryTask = nil
            libraryStore.clear()
            musicChannels = MusicChannels()
        }
        PageCache.shared.clear()
        NewReleases.reset()
        catalog.clearSuggestions()

        // The last song comes back to the player bar a moment later, behind the home page's
        // first requests; not if something was started meanwhile (restoreLastSession), nor
        // for an earlier session.
        let id = sessionID
        restoreTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled, self.sessionID == id else { return }
            await RequestGate.Priority.$forced.withValue(.normal) { await self.playback.restoreLastSession() }
        }
    }
}

extension YTMusic: LibrarySource {}
