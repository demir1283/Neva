import Foundation
import Observation

/// Coordinates playback requests, the queue and the UI. PlaybackState owns
/// the observable clock and PlaybackEvents receives the player's callbacks.
@MainActor @Observable
final class PlaybackController {
    private let state = PlaybackState()
    private let metrics = EngineLog.enabled ? PlaybackMetrics() : nil
    private let events: PlaybackEvents
    private var audio: AudioPlayer? { events.audio }

    var track: TrackInfo? { state.track }
    func isCurrentTrack(_ videoID: String?) -> Bool { state.isCurrent(videoID) }
    var isPlaying: Bool { state.isPlaying }
    var isLoading: Bool { state.isLoading }
    var hasVideo: Bool { false }
    var repeatMode: RepeatMode { state.repeatMode }
    var position: Double { state.position }
    var positionDate: Date { state.positionDate }
    var streamInfo: String { state.streamInfo }
    private(set) var likeStatus: LikeStatus = .indifferent
    private(set) var queue = QueuePanelRows()
    /// Artist / album links for a track (from the API), with the track they are for: one
    /// observed value, so whatever reads them is told when they come for the playing track.
    private(set) var trackMeta: TrackMetaState?

    private let queues: QueueCoordinator
    @ObservationIgnored private var accountEpoch = 0

    func resetAccount() {
        saveSession()
        sessions.activate(.pending)
        accountEpoch += 1
        metrics?.reset()
        queues.resetAccount()
        invalidatePlayback()
        audioSettings.cancelSleep()
        audio?.stop()
        listenTracker.resetAccount(track: track)
        streams.resetAccount()
        events.recovery.reset()
        state.resetAccount()
        trackMeta = nil
        likeStatus = .indifferent
        publishQueue()
        pushNowPlaying()
    }
    // Distinguishes consecutive plays even when the video ID is identical.
    private(set) var playToken = 0
    @ObservationIgnored private var streamTask: Task<Void, Never>?

    private func invalidatePlayback() {
        playToken += 1
        streamTask?.cancel()
        streamTask = nil
    }
    private let streams: StreamStore
    @ObservationIgnored private let sessions = PlaybackSessionStore()

    /// Artists of the current track, as links.
    var currentArtists: [ArtistRef] {
        if let t = track, !t.artistLinks.isEmpty { return t.artistLinks }
        guard let m = trackMeta, m.videoId == track?.videoId else { return [] }
        return m.meta?.artists ?? []
    }

    /// Album of the current track, if known.
    var currentAlbumId: String? {
        if let a = track?.albumLink { return a.id }
        guard let m = trackMeta, m.videoId == track?.videoId else { return nil }
        return m.meta?.album?.id
    }

    @ObservationIgnored private let nowPlaying: NowPlayingBridge
    @ObservationIgnored private var lastNowPlayingPush = Date.distantPast

    @ObservationIgnored private let source: any PlaybackSource
    private let ratings: RatingStore
    @ObservationIgnored private let listenTracker: ListenTracker
    @ObservationIgnored private let audioSettings: AudioSettings

    private var loggedIn: Bool { source.loggedIn }

    private func call<T: Decodable>(_ name: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        return try await source.call(name, args, as: type)
    }

    init(source: any PlaybackSource, ratings: RatingStore, listenTracker: ListenTracker, audioSettings: AudioSettings) {
        self.source = source
        streams = StreamStore(source: source)
        queues = QueueCoordinator(source: source, ratings: ratings)
        self.ratings = ratings
        self.listenTracker = listenTracker
        self.audioSettings = audioSettings
        events = PlaybackEvents(state: state, queues: queues, streams: streams,
                                audioSettings: audioSettings, listenTracker: listenTracker)
        nowPlaying = NowPlayingBridge()
        events.host = self
        queues.host = self
        nowPlaying.snapshot = { [weak self] in
            guard let self else { return nil }
            return NowPlayingState(track: self.track, playing: self.isPlaying,
                                   loading: self.isLoading || self.state.resolving,
                                   position: self.position(at: Date()),
                                   queueIndex: self.queues.store.index, queueCount: self.queues.store.items.count)
        }
        nowPlaying.activate()
    }

    // MARK: - Last session (shown, paused, at launch)

    func activateSession(_ scope: AccountScope) { sessions.activate(scope) }
    func claimLegacySession(_ scope: AccountScope) { sessions.claimLegacy(scope) }

    private func saveSession() {
        guard !state.resolving, let track, queues.store.items.indices.contains(queues.store.index) else { return }
        let song = queues.store.items[queues.store.index]
        guard song.videoId == track.videoId else { return }
        sessions.save(song, position: state.resumeAt ?? position(at: Date()))
    }

    /// Called when the app quits.
    func saveSessionNow() { saveSession() }

    /// The app is quitting: note the play in progress, save where it was.
    func prepareToQuit() {
        invalidatePlayback()
        metrics?.cancel()
        listenTracker.end(.stop, track: track)
        saveSession()
    }

    /// Rebuild the selected song's queue and show it paused at launch.
    func restoreLastSession() async {
        let epoch = accountEpoch
        let token = playToken
        func stillIdle() -> Bool {
            !Task.isCancelled && epoch == accountEpoch && token == playToken && track == nil && !state.resolving
        }
        guard stillIdle() else { return }
        let saved = sessions.load()
        var history: BrowsePage?
        if loggedIn {
            history = try? await call("browse", ["browseId": "FEmusic_history"], as: BrowsePage.self)
        }
        guard stillIdle() else { return }
        guard let selection = sessions.select(saved: saved, history: history) else { return }

        switch selection {
        case .local(let point):
            let e = point.song
            let rebuilt = await queues.rebuild(for: e)
            guard stillIdle() else { return }
            queues.restore(e, from: rebuilt)
            showRestored(position: point.position)
            EngineLog.write("Son oturum geri yüklendi: \(e.title)")
        case .history(let latest):
            guard let q = await queues.historyQueue(for: latest), stillIdle() else { return }
            queues.install(q)
            showRestored(position: 0)
            EngineLog.write("Geçmişten son şarkı: \(latest.title)")
        }
    }

    private func showRestored(position p: Double) {
        let e = queues.store.items[queues.store.index]
        let (info, links) = trackInfo(for: e)
        state.restore(info, at: p)
        likeStatus = ratings.resolvedLike(e.like, info)
        publishQueue()
        pushNowPlaying()
        if links.isEmpty, let vid = e.videoId { loadTrackMeta(vid) }
        // If the queue couldn't be rebuilt (e.g. the network wasn't up yet at launch),
        // "Sıradaki" would stay empty: fill it with the song's radio, retrying a few times.
        queues.fillRestoredQueue()
    }

    private func trackInfo(for e: QueueEntry) -> (TrackInfo, [BylineLink]) {
        var links = (e.artists ?? []).map { BylineLink(text: $0.name, kind: .artist, id: $0.id) }
        if let a = e.album { links.append(BylineLink(text: a.name, kind: .album, id: a.id)) }
        let names = (e.artists ?? []).map(\.name)
        let info = TrackInfo(videoId: e.videoId ?? "", title: e.title,
                             artist: names.isEmpty ? e.subtitle : names.joined(separator: ", "),
                             album: e.album?.name ?? "", artwork: e.art ?? e.thumbnail,
                             duration: e.seconds, links: links)
        return (info, links)
    }

    func position(at date: Date) -> Double { state.position(at: date) }

    // MARK: - Starting playback

    /// `seed`: the card that was clicked. YouTube Music describes a regular YouTube upload
    /// in its own words (another title, often one artist); the song that starts keeps the
    /// title and artists the card showed, so the player and the card agree.
    func play(endpoint: String, context: String? = nil, seed: MediaItem? = nil, shuffle: Bool = false,
              selectedAt: ContinuousClock.Instant? = nil) {
        let attempt = metrics?.begin(.selection, at: selectedAt ?? .now)
        attempt?.mark(.endpoint)
        queues.beginLoading()
        state.beginLoading()
        events.recovery.reset()
        invalidatePlayback()
        let token = playToken
        audio?.pause()
        Task {
            guard token == playToken else { return }
            do {
                let q = try await queues.load(endpoint: endpoint, context: context)
                guard token == playToken else { return }
                queues.install(q, seed: seed, shuffle: shuffle)
                attempt?.mark(.queue)
                startTrack(queues.store.index, attempt: attempt)
            } catch {
                guard token == playToken else { return }
                attempt?.finish(.failed)
                state.failed(error.localizedDescription, loadingQueue: true)
            }
        }
    }

    func stream(for videoId: String) async throws -> ResolvedStream {
        try await stream(for: videoId, attempt: nil)
    }

    private func stream(for videoId: String, attempt: PlaybackMetrics.Attempt?) async throws -> ResolvedStream {
        try await streams.resolve(videoId, attempt: attempt) {
            (track?.videoId, queues.nextID)
        }
    }

    /// `crossfade` > 0: the song before keeps playing and fades out under this one (see
    /// crossfadeToNext); it counts as heard to the end.
    func startTrack(_ index: Int, startAt: Double, crossfade: Double) {
        startTrack(index, startAt: startAt, crossfade: crossfade,
                   retry: crossfade == 0, attempt: metrics?.begin(crossfade > 0 ? .crossfade : .retry))
    }

    private func startTrack(_ index: Int, startAt: Double = 0, crossfade: Double = 0,
                            retry: Bool = false, attempt: PlaybackMetrics.Attempt?) {
        guard queues.store.items.indices.contains(index) else {
            attempt?.finish(.failed)
            return
        }
        if !retry {
            streams.beginTrack()
            listenTracker.end(crossfade > 0 ? .done : .skip, track: track)
        }
        invalidatePlayback()
        let token = playToken
        queues.select(index)
        events.recovery.cancelAdvance()
        let e = queues.store.items[index]
        guard let vid = e.videoId else { advance(); return }
        let player = events.ensureAudio()
        let requested = Date()
        EngineLog.write("Çalma isteği \(vid)\(startAt > 1 ? " (\(Int(startAt)). sn'den)" : "")")

        let (info, trackLinks) = trackInfo(for: e)
        state.start(info, at: startAt, requested: requested)
        if crossfade == 0 { player.pause() }
        likeStatus = ratings.resolvedLike(e.like, info)
        publishQueue()
        pushNowPlaying()
        if trackLinks.isEmpty && (!retry || trackMeta?.videoId != vid) { loadTrackMeta(vid) }

        streamTask = Task {
            guard token == playToken else { return }
            defer { if token == playToken { streamTask = nil } }
            do {
                let s = try await PlaybackRecovery.resolve {
                    try await self.stream(for: vid, attempt: attempt)
                }
                guard token == playToken else { return }
                EngineLog.write(String(format: "Akış çözüldü %@ (+%.1f sn)", vid, Date().timeIntervalSince(requested)))
                state.streamReady(s)
                streams.willPlay(s)
                attempt?.playlist = s.playlist != nil
                player.load(url: s.playURL, headers: s.headers, duration: s.duration, autoplay: true, startAt: startAt,
                            gain: audioSettings.gain(forSong: s.loudnessDb), crossfade: crossfade, attempt: attempt)
                if let db = s.loudnessDb {
                    EngineLog.write(String(format: "Ses yüksekliği %@: %+.1f dB → kazanç %.2f", vid, db, AudioSettings.gain(for: db)))
                } else {
                    EngineLog.write("Ses yüksekliği \(vid): bilgi yok")
                }
                pushNowPlaying()
                saveSession()
                if !retry { listenTracker.begin(e, startAt: startAt) }
                queues.afterStart(vid)
            } catch {
                guard token == playToken else { return }
                attempt?.finish(.failed)
                if PlaybackRecovery.isTransient(error) {
                    events.suspend(error.localizedDescription, at: startAt)
                    saveSession()
                } else {
                    events.handleFailure(error.localizedDescription)
                }
            }
        }
    }

    private func loadTrackMeta(_ videoId: String) {
        let token = playToken
        Task {
            guard token == playToken else { return }
            let meta = try? await call("trackMeta", ["videoId": videoId], as: TrackMeta.self)
            if token == playToken, track?.videoId == videoId {
                trackMeta = TrackMetaState(videoId: videoId, meta: meta)
            }
        }
    }

    func publishQueue() {
        let out = queues.store.panelRows
        if out.change != queue.change || out.ratingRevision != queue.ratingRevision { queue = out }
        let upcoming = queues.store.hasUpcoming
        if upcoming != hasUpcoming { hasUpcoming = upcoming }
    }

    func pushNowPlaying() {
        lastNowPlayingPush = Date()
        nowPlaying.refresh()
    }

    func playbackTick(_ seconds: Double, now: Date) {
        queues.prepareIfDue()
        listenTracker.note(seconds, playing: track?.videoId, loggedIn: loggedIn)
        if now.timeIntervalSince(lastNowPlayingPush) > 5 { pushNowPlaying() }
        if sessions.shouldSave(at: now) { saveSession() }
    }

    func advance() { advance(.automatic) }

    private func advance(_ kind: PlaybackMetrics.Kind) {
        let n = queues.store.index + 1
        if n < queues.store.items.count {
            startTrack(n, attempt: metrics?.begin(kind))
        } else if queues.store.continuation != nil ||
                    (queues.store.isAtLast && !queues.store.upNextCleared && repeatMode != .all) {
            let attempt = metrics?.begin(kind)
            state.setPaging(true)
            let token = playToken
            let generation = queues.generation
            Task {
                guard token == playToken, generation == queues.generation else { return }
                await queues.ensureUpcoming()
                guard token == playToken, generation == queues.generation else { return }
                if queues.store.index + 1 < queues.store.items.count {
                    attempt?.mark(.queue)
                    startTrack(queues.store.index + 1, attempt: attempt)
                } else if repeatMode == .all, queues.store.continuation == nil, !queues.store.items.isEmpty {
                    startTrack(queues.store.firstIndex(disliked: ratings.leftOut), attempt: attempt)
                } else { finishQueue() }
            }
        } else if repeatMode == .all, !queues.store.items.isEmpty {
            startTrack(queues.store.firstIndex(disliked: ratings.leftOut), attempt: metrics?.begin(kind))
        } else {
            finishQueue()
        }
    }

    func finishQueue() {
        metrics?.cancel()
        audio?.pause()
        audio?.seek(to: 0)
        state.stop(rewind: true)
        pushNowPlaying()
    }

    // MARK: - Transport

    func togglePlay() {
        guard track != nil, !state.resolving else { return }
        // Restored at launch and not loaded yet: start it where it was left.
        if let at = state.resumeAt, audio?.hasItem != true {
            EngineLog.write("Kullanıcı: çal (kaldığı yerden, \(Int(at)). sn)")
            events.recovery.reset()
            startTrack(queues.store.index, startAt: at, attempt: metrics?.begin(.resume))
            return
        }
        guard let audio, audio.hasItem else { return }
        state.toggle(at: audio.currentTime)
        EngineLog.write("Kullanıcı: \(isPlaying ? "çal" : "duraklat")")
        if isPlaying { audio.play() } else { audio.pause() }
        pushNowPlaying()
        if !isPlaying {
            listenTracker.pause()
            saveSession()
        }
    }

    func next() {
        guard track != nil else { return }
        events.recovery.reset()
        advance(.next)
    }

    func previous() {
        guard track != nil else { return }
        // Past the songs disliked meanwhile; without one before it, to its start.
        if position(at: Date()) <= 3, let before = queues.store.previousIndex(disliked: ratings.leftOut) {
            events.recovery.reset()
            startTrack(before, attempt: metrics?.begin(.previous))
        } else {
            seek(to: 0)
        }
    }

    func seek(to t: Double) {
        state.seek(to: t, hasItem: audio?.hasItem == true)
        audio?.seek(to: t)
        pushNowPlaying()
    }

    /// The sleep timer ran out: the usual pause (listening reported).
    func sleepTimerPause() {
        if isPlaying { togglePlay() }
    }

    /// Quitting: the sound fades out first; `done` follows (the app waits for it).
    func fadeOutForQuit(then done: @escaping () -> Void) {
        guard isPlaying, let audio else { done(); return }
        audio.pause(then: done)
    }

    // MARK: - Ratings

    func like() {
        guard let id = track?.videoId else { return }
        rate(videoId: id, status: likeStatus == .like ? .indifferent : .like)
    }

    func dislike() {
        guard let id = track?.videoId else { return }
        rate(videoId: id, status: likeStatus == .dislike ? .indifferent : .dislike)
    }

    func rate(videoId: String, status: LikeStatus, confirmed: (() -> Void)? = nil) {
        ratings.submit(videoId, status, track: track, confirmed: confirmed)
        guard track?.videoId == videoId else { return }
        likeStatus = status
        if status == .dislike { next() }
    }

    // MARK: - The listener's own queue

    /// Whether anything comes after the current song (for "Sırayı Boşalt").
    private(set) var hasUpcoming = false

    var queueGeneration: Int { queues.generation }

    func queueRows(endpoint: String, single videoId: String? = nil) async -> [QueueEntry] {
        await queues.queueRows(endpoint: endpoint, single: videoId)
    }

    func enqueue(_ rows: [QueueEntry], next: Bool) {
        if queues.enqueue(rows, next: next) { saveSession() }
    }

    func removeFromQueue(rowKey: UInt64) {
        guard let index = queues.store.upcomingIndex(for: rowKey) else { return }
        if queues.removeFromQueue(index: index) { saveSession() }
    }

    /// A song hidden without a rating: out of what comes up.
    func leaveOut(_ videoId: String) {
        if queues.leaveOut(videoId) { saveSession() }
    }

    func leaveOut(artistId: String) {
        if queues.leaveOut(artistId: artistId) { saveSession() }
    }

    func discardHistoryIndex() { queues.discardHistoryIndex() }
    func refreshHistoryIndex() { queues.refreshHistoryIndex() }

    func clearUpcoming() {
        guard queues.clearUpcoming() else { return }
        state.setPaging(false)
        saveSession()
    }

    func shuffle() { queues.shuffle() }

    func cycleRepeat() {
        let previous = repeatMode
        state.repeatMode = previous.next
        queues.repeatChanged(from: previous)
    }

    func playQueue(rowKey: UInt64) {
        guard let index = queues.store.upcomingIndex(for: rowKey) else { return }
        events.recovery.reset()
        startTrack(index, attempt: metrics?.begin(.queue))
    }

    // MARK: - Media keys / Control Center

    func remoteSetPlaying(_ wantPlaying: Bool?) {
        if let wantPlaying {
            if isPlaying != wantPlaying { togglePlay() }
        } else {
            togglePlay()
        }
    }

    func remoteNext() { next() }
    func remotePrevious() { previous() }
}

extension PlaybackController: AudioSettingsHost, PlaybackEventHost {}

extension PlaybackController: RatingStoreDelegate {
    func ratingDidCommit(_ videoId: String, status: LikeStatus) {
        queues.ratingDidCommit(videoId, status: status)
    }

    func ratingsDidRefresh(videoId: String?) {
        guard let t = track, videoId == nil || videoId == t.videoId,
              queues.store.items.indices.contains(queues.store.index),
              queues.store.items[queues.store.index].videoId == t.videoId else { return }
        likeStatus = ratings.resolvedLike(queues.store.items[queues.store.index].like, t)
    }
}

extension PlaybackController: QueueHost {
    var hasAudioItem: Bool { audio?.hasItem == true }
    var canBufferNext: Bool { isPlaying && !isLoading && !state.awaitingPlayback }
    func prepareNext(_ stream: ResolvedStream) {
        audio?.prepareNext(url: stream.playURL, headers: stream.headers)
    }
    func discardNext() { audio?.discardNext() }
}
