import Foundation
import Observation

/// What the account's own stream needs from the engine: the data script and the player
/// script's details (found at start-up); the anonymous route needs the visitor id.
struct StreamRoute {
    let bridge: (any BridgeTransport)?
    let playerJS: URL?
    let sts: Int?
    let visitorData: String?
}

/// What playback needs from the engine.
@MainActor
protocol PlaybackSource: CommandSource {
    var loggedIn: Bool { get }
    var streamRoute: StreamRoute { get }
}

/// Playing: the current song and where it is, the play queue (QueueStore), starting songs
/// (their streams, the player's callbacks, the next song made ready), the transport, the
/// last session at launch, ratings and the songs kept out of queues, and macOS's Now
/// Playing.
///
/// Observed on its own: YTMusic keeps one and forwards `track`, `isPlaying`, `position`,
/// `queue` and the rest under the same names, so the views follow this controller's
/// changes. It reaches the engine through `PlaybackSource`; the listening reports and the
/// sound settings are their own parts (ListenTracker, AudioSettings).
@MainActor @Observable
final class PlaybackController {
    // Player
    private(set) var track: TrackInfo?
    private(set) var isPlaying = false
    private(set) var isLoading = false
    /// Kept for the views; audio-only playback never has video frames.
    private(set) var hasVideo = false
    private(set) var likeStatus: LikeStatus = .indifferent
    private(set) var repeatMode: RepeatMode = .off
    private(set) var position: Double = 0
    private(set) var positionDate = Date()
    private(set) var queue: [QueueEntry] = []
    /// Artist / album links for a track (from the API), with the track they are for: one
    /// observed value, so whatever reads them is told when they come for the playing track.
    private(set) var trackMeta: TrackMetaState?

    // Queue
    /// The play queue and its rules (QueueStore). Not observed, as before: the views read
    /// `queue` and `hasUpcoming`, which `publishQueue` sets from it.
    @ObservationIgnored private var queueStore = QueueStore()
    @ObservationIgnored private var loadingMore = false
    @ObservationIgnored private var playToken = 0
    @ObservationIgnored private var resolving = false
    @ObservationIgnored private var streams: [String: ResolvedStream] = [:]
    @ObservationIgnored private var retriedVideo: String?
    @ObservationIgnored private var currentSource = ""
    @ObservationIgnored private var failuresInARow = 0
    /// Set when the last session was restored at launch: where to continue on Play.
    @ObservationIgnored private var resumeAt: Double?
    @ObservationIgnored private var lastSessionSave = Date.distantPast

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

    @ObservationIgnored private var audio: AudioPlayer?
    @ObservationIgnored private let nowPlaying: NowPlayingBridge
    /// What is being played and how, e.g. "AAC 256 kbps (Premium)" (Oynatma menüsü).
    private(set) var streamInfo = ""
    /// Videos whose signed stream failed in AVPlayer: use the anonymous route for them.
    @ObservationIgnored private var unsignedOnly: Set<String> = []
    /// Videos whose playlist (`DashToHLS`) failed in AVPlayer: play their file as it is.
    @ObservationIgnored private var directOnly: Set<String> = []
    /// Whether the playing song was given to AVPlayer as such a playlist.
    @ObservationIgnored private var currentViaPlaylist = false
    @ObservationIgnored private var playGuard = Date.distantPast
    @ObservationIgnored private var seekGuard = Date.distantPast
    @ObservationIgnored private var lastNowPlayingPush = Date.distantPast

    @ObservationIgnored weak var source: (any PlaybackSource)?
    @ObservationIgnored private let listenTracker: ListenTracker
    @ObservationIgnored private let audioSettings: AudioSettings

    private var loggedIn: Bool { source?.loggedIn ?? false }

    private func call<T: Decodable>(_ name: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        guard let source else { throw EngineError.notReady }
        return try await source.call(name, args, as: type)
    }

    init(listenTracker: ListenTracker, audioSettings: AudioSettings) {
        self.listenTracker = listenTracker
        self.audioSettings = audioSettings
        nowPlaying = NowPlayingBridge()
        nowPlaying.snapshot = { [weak self] in
            guard let self else { return nil }
            return NowPlayingState(track: self.track, playing: self.isPlaying,
                                   loading: self.isLoading || self.resolving,
                                   position: self.position(at: Date()),
                                   queueIndex: self.queueStore.index, queueCount: self.queueStore.items.count)
        }
        nowPlaying.activate()
    }

    // MARK: - Last session (shown, paused, at launch)

    /// Only the current song and where it was (a few hundred bytes); the queue is rebuilt.
    private struct SavedSession: Codable {
        var items: [QueueEntry]
        var index: Int
        var position: Double
        var continuation: String?
        /// When it was saved (absent in sessions saved before 3.2.1).
        var savedAt: Date? = nil
    }

    private static let sessionKey = "lastSong"

    private func saveSession() {
        guard queueStore.items.indices.contains(queueStore.index) else { return }
        lastSessionSave = Date()
        let s = SavedSession(items: [queueStore.items[queueStore.index]], index: 0,
                             position: resumeAt ?? position(at: Date()), continuation: nil, savedAt: Date())
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.sessionKey) }
    }

    /// Called when the app quits.
    func saveSessionNow() { saveSession() }

    /// The app is quitting: note the play in progress, save where it was.
    func prepareToQuit() {
        listenTracker.end(.stop, track: track)
        saveSession()
    }

    /// Puts the last played song in the player bar and side panel, paused: the one this app
    /// played last, where it was left, with its queue. The account's YouTube Music history
    /// takes its place only when it is plainly newer — something played today (on another
    /// device) while this app last played on an earlier day. The history alone used to
    /// decide, and since its top often lags behind (a play reaches it late, or not at all),
    /// the same old song kept coming back.
    func restoreLastSession() async {
        guard track == nil else { return }
        let saved = UserDefaults.standard.data(forKey: Self.sessionKey)
            .flatMap { try? JSONDecoder().decode(SavedSession.self, from: $0) }
        var latest: MediaItem?
        var latestToday = false
        if loggedIn, let page = try? await call("browse", ["browseId": "FEmusic_history"], as: BrowsePage.self) {
            if let section = page.sections.first(where: { $0.items.contains(where: \.isTrack) }) {
                latest = section.items.first { $0.isTrack }
                latestToday = ["bugün", "today"].contains(section.title.lowercased(with: Locale(identifier: "tr_TR")))
            }
        }
        guard track == nil else { return }   // something was started meanwhile

        let savedSong = saved.flatMap { s in s.items.indices.contains(s.index) ? s.items[s.index] : nil }
        let historyIsNewer: Bool = {
            guard let latest, latest.videoId != savedSong?.videoId else { return false }
            guard savedSong != nil else { return true }
            guard latestToday, let at = saved?.savedAt else { return false }
            return at < Calendar.current.startOfDay(for: Date())
        }()
        if let latest, savedSong != nil, latest.videoId != savedSong?.videoId {
            EngineLog.write("Son oturum: bu Mac'te \(savedSong?.title ?? "?"), geçmişte \(latest.title)\(latestToday ? " (bugün)" : "")"
                            + " → \(historyIsNewer ? "geçmiş" : "bu Mac")")
        }

        if let s = saved, s.items.indices.contains(s.index), !historyIsNewer {
            let e = s.items[s.index]
            // Rebuild the queue for that song (its list/radio), keep the saved position. If
            // the saved list no longer contains the song, fall back to the song's radio.
            var rebuilt: WatchQueue?
            if let vid = e.videoId {
                if let ep = e.endpoint,
                   let q = try? await call("watchQueue", ["endpoint": ep, "context": ""], as: WatchQueue.self),
                   q.items.contains(where: { $0.videoId == vid }) {
                    rebuilt = q
                } else {
                    rebuilt = try? await call("watchQueue", ["endpoint": Self.watchJSON(vid), "context": ""], as: WatchQueue.self)
                }
            }
            if let vid = e.videoId, let q = rebuilt, !q.items.isEmpty, track == nil {
                let (list, current) = arranged(q, keep: q.items.firstIndex { $0.videoId == vid })
                queueStore.items = list
                queueStore.continuation = q.continuation
                queueStore.index = list.firstIndex { $0.videoId == vid } ?? min(max(0, current), list.count - 1)
            } else {
                guard track == nil else { return }
                queueStore.items = [e]
                queueStore.index = 0
                queueStore.continuation = nil
                queueStore.isRadio = false
            }
            showRestored(position: s.position)
            EngineLog.write("Son oturum geri yüklendi: \(s.items[s.index].title)")
        } else if let latest, let vid = latest.videoId {
            let ep = latest.play ?? Self.watchJSON(vid)
            guard let q = try? await call("watchQueue", ["endpoint": ep, "context": ""], as: WatchQueue.self),
                  !q.items.isEmpty, track == nil else { return }
            let (list, current) = arranged(q, keep: min(max(0, q.current), q.items.count - 1))
            queueStore.items = list
            queueStore.continuation = q.continuation
            queueStore.index = min(max(0, current), list.count - 1)
            showRestored(position: 0)
            EngineLog.write("Geçmişten son şarkı: \(latest.title)")
        }
    }

    private func showRestored(position p: Double) {
        let e = queueStore.items[queueStore.index]
        let (info, links) = trackInfo(for: e)
        track = info
        let start = info.duration > 0 && p >= info.duration - 2 ? 0 : max(0, p)
        position = start
        positionDate = Date()
        resumeAt = start
        isPlaying = false
        isLoading = false
        likeStatus = resolvedLike(e.like, info)
        streamInfo = ""
        publishQueue()
        pushNowPlaying()
        if links.isEmpty, let vid = e.videoId { loadTrackMeta(vid) }
        // If the queue couldn't be rebuilt (e.g. the network wasn't up yet at launch),
        // "Sıradaki" would stay empty: fill it with the song's radio, retrying a few times.
        Task { await ensureUpcoming() }
    }

    /// When nothing follows the current song — the list ran out, or a song near its end was
    /// picked from "Sıradaki" — the list's next page comes first; when there is none (or it
    /// brings nothing new), the song's radio follows, as YouTube Music does. Retries with a
    /// growing pause, since right after launch the connection may still be coming up.
    private func ensureUpcoming() async {
        guard !queueStore.upNextCleared else { return }
        if queueStore.continuation != nil, queueStore.items.indices.contains(queueStore.index), queueStore.index == queueStore.items.count - 1 {
            await loadMoreQueue()
        }
        for attempt in 0..<4 {
            // "Tümünü tekrarla" starts the list over instead.
            guard repeatMode != .all, queueStore.items.indices.contains(queueStore.index), queueStore.index == queueStore.items.count - 1,
                  let vid = queueStore.items[queueStore.index].videoId else { return }
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000) }
            guard let q = try? await call("watchQueue", ["endpoint": Self.watchJSON(vid), "context": ""],
                                          as: WatchQueue.self) else { continue }
            // Still the same song, still at the end of the queue?
            guard queueStore.items.indices.contains(queueStore.index), queueStore.items[queueStore.index].videoId == vid,
                  queueStore.index == queueStore.items.count - 1 else { return }
            let known = Set(queueStore.items.compactMap(\.videoId))
            let fresh = q.items.filter { e in e.videoId.map { !known.contains($0) } ?? false }
            let upcoming = filtered(fresh, keep: nil).0
            guard !upcoming.isEmpty else { return }
            queueStore.isRadio = true
            appendUpcoming(upcoming)
            queueStore.continuation = q.continuation
            publishQueue()
            EngineLog.write("Sıra tamamlandı: \(upcoming.count) şarkı eklendi (\(vid))")
            return
        }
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

    /// Smoothly interpolated playback position for the progress bar.
    func position(at date: Date) -> Double {
        guard isPlaying, !isLoading else { return position }
        let p = position + date.timeIntervalSince(positionDate)
        if let d = track?.duration, d > 0 { return min(p, d) }
        return p
    }

    // MARK: - Starting playback

    /// `seed`: the card that was clicked. YouTube Music describes a regular YouTube upload
    /// in its own words (another title, often one artist); the song that starts keeps the
    /// title and artists the card showed, so the player and the card agree.
    func play(endpoint: String, context: String? = nil, seed: MediaItem? = nil) {
        isLoading = true
        failuresInARow = 0
        playToken += 1
        let token = playToken
        resolving = true
        queueStore.upNextCleared = false
        audio?.pause()
        Task {
            do {
                let q: WatchQueue = try await call("watchQueue", ["endpoint": endpoint, "context": context ?? ""])
                guard token == playToken else { return }
                guard !q.items.isEmpty else { throw StreamError.noFormat }
                var (list, current) = arranged(q, keep: min(max(0, q.current), q.items.count - 1))
                if let seed, let vid = seed.videoId, list.indices.contains(current), list[current].videoId == vid {
                    if !seed.title.isEmpty { list[current].title = seed.title }
                    if !seed.artists.isEmpty { list[current].artists = seed.artists }
                }
                queueStore.items = list
                queueStore.continuation = q.continuation
                retriedVideo = nil
                startTrack(current)
            } catch {
                guard token == playToken else { return }
                resolving = false
                isLoading = false
                streamInfo = M.t("Çalınamadı: \(error.localizedDescription)", "Couldn't play: \(error.localizedDescription)")
            }
        }
    }

    /// When the current song was asked for; cleared once its sound starts (diagnostic log).
    @ObservationIgnored private var playRequestedAt: Date?

    private func ensureAudio() -> AudioPlayer {
        if let audio { return audio }
        let a = AudioPlayer()
        audioSettings.attach(a)
        // Plays to the output chosen in the player bar (or the system one) and follows it.
        let outputs = AudioOutputs.shared
        outputs.start()
        a.outputDeviceUID = outputs.activeUID
        outputs.onChange = { [weak a] uid in a?.outputDeviceUID = uid }
        a.onTime = { [weak self] t in self?.audioTime(t) }
        a.onState = { [weak self] playing, buffering in self?.audioState(playing: playing, buffering: buffering) }
        a.onEnded = { [weak self] in self?.audioEnded() }
        a.onFailed = { [weak self] message in self?.audioFailed(message) }
        a.onCrossfade = { [weak self] in self?.crossfadeToNext() }
        audio = a
        return a
    }

    private func stream(for videoId: String) async throws -> ResolvedStream {
        if let s = streams[videoId], s.expires > Date() { return s }
        var errors: [String] = []
        var result: ResolvedStream?
        // 1) The account's own stream, exactly what YouTube Music's player would play.
        let route = source?.streamRoute
        if loggedIn, let bridge = route?.bridge, !unsignedOnly.contains(videoId) {
            do {
                result = try await StreamResolver.resolveSigned(videoId: videoId, bridge: bridge,
                                                                playerJS: route?.playerJS, sts: route?.sts)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                errors.append(M.t("hesap akışı: \(error.localizedDescription)", "account stream: \(error.localizedDescription)"))
                EngineLog.write("Akış (hesap) \(videoId): \(error.localizedDescription)")
            }
        }
        // 2) Anonymous app clients (128 kbps).
        if result == nil {
            do {
                result = try await StreamResolver.resolve(videoId: videoId, visitorData: route?.visitorData)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                errors.append(M.t("uygulama akışı: \(error.localizedDescription)", "app stream: \(error.localizedDescription)"))
                EngineLog.write("Akış (uygulama) \(videoId): \(error.localizedDescription)")
            }
        }
        guard var s = result else { throw StreamError.unplayable(errors.joined(separator: "; ")) }
        EngineLog.write("Akış \(videoId): \(s.label) [\(s.source)]")
        if !directOnly.contains(videoId) {
            s.playlist = await DashToHLS.shared.playlist(for: s, key: videoId)
        }
        // Only the current and the next track's address are kept.
        let keep: Set<String> = [track?.videoId, queueStore.items.indices.contains(queueStore.index + 1) ? queueStore.items[queueStore.index + 1].videoId : nil]
            .compactMap { $0 }.reduce(into: Set<String>()) { $0.insert($1) }
        streams = streams.filter { keep.contains($0.key) }
        streams[videoId] = s
        return s
    }

    private static func watchJSON(_ videoId: String) -> String {
        "{\"watchEndpoint\":{\"videoId\":\"\(videoId)\"}}"
    }

    /// `crossfade` > 0: the song before keeps playing and fades out under this one (see
    /// crossfadeToNext); it counts as heard to the end.
    private func startTrack(_ index: Int, startAt: Double = 0, crossfade: Double = 0) {
        guard queueStore.items.indices.contains(index) else { return }
        listenTracker.end(crossfade > 0 ? .done : .skip, track: track)
        playToken += 1
        let token = playToken
        queueStore.index = index
        resumeAt = nil
        let e = queueStore.items[index]
        guard let vid = e.videoId else { advance(); return }
        let player = ensureAudio()
        resolving = true
        if crossfade == 0 { player.pause() }
        let requested = Date()
        playRequestedAt = requested
        EngineLog.write("Çalma isteği \(vid)\(startAt > 1 ? " (\(Int(startAt)). sn'den)" : "")")

        let (info, trackLinks) = trackInfo(for: e)
        track = info
        position = startAt
        positionDate = Date()
        isLoading = true
        isPlaying = true
        likeStatus = resolvedLike(e.like, info)
        publishQueue()
        pushNowPlaying()
        if trackLinks.isEmpty { loadTrackMeta(vid) }

        Task {
            do {
                let s = try await stream(for: vid)
                guard token == playToken else { return }
                EngineLog.write(String(format: "Akış çözüldü %@ (+%.1f sn)", vid, Date().timeIntervalSince(requested)))
                if info.duration <= 0, s.duration > 0 {
                    track = TrackInfo(videoId: vid, title: info.title, artist: info.artist, album: info.album,
                                      artwork: info.artwork, duration: s.duration.rounded(.down), links: trackLinks)
                }
                streamInfo = s.label + (s.source == "signed" ? M.t(" · hesabınla", " · with your account") : "")
                currentSource = s.source
                currentViaPlaylist = s.playlist != nil
                resolving = false
                failuresInARow = 0
                player.load(url: s.playURL, headers: s.headers, duration: s.duration, autoplay: true, startAt: startAt,
                            gain: audioSettings.gain(forSong: s.loudnessDb), crossfade: crossfade)
                if let db = s.loudnessDb {
                    EngineLog.write(String(format: "Ses yüksekliği %@: %+.1f dB → kazanç %.2f", vid, db, AudioSettings.gain(for: db)))
                } else {
                    EngineLog.write("Ses yüksekliği \(vid): bilgi yok")
                }
                pushNowPlaying()
                saveSession()
                listenTracker.begin(e, startAt: startAt, radio: queueStore.isRadio)
                afterStart(vid)
            } catch {
                guard token == playToken else { return }
                resolving = false
                skipUnplayable(error.localizedDescription)
            }
        }
    }

    private func loadTrackMeta(_ videoId: String) {
        Task {
            let meta = try? await call("trackMeta", ["videoId": videoId], as: TrackMeta.self)
            if track?.videoId == videoId {
                trackMeta = TrackMetaState(videoId: videoId, meta: meta)
            }
        }
    }

    /// A track that can't be played is skipped (like the official apps do); after a few
    /// in a row playback stops instead of running through the whole queue.
    private func skipUnplayable(_ reason: String) {
        EngineLog.write("Çalınamadı \(track?.videoId ?? "?"): \(reason)")
        streamInfo = M.t("Çalınamadı: \(reason)", "Couldn't play: \(reason)")
        failuresInARow += 1
        guard failuresInARow < 3, queueStore.index + 1 < queueStore.items.count else {
            finishQueue()
            return
        }
        let token = playToken
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard token == playToken else { return }
            advance()
        }
    }

    private func afterStart(_ videoId: String) {
        if queueStore.index >= queueStore.items.count - 3 {
            Task {
                await loadMoreQueue()
                await ensureUpcoming()
            }
        }
        // Resolve the next track's address now, and once this one has played a few seconds
        // (not while skipping through) load the next one's first 10 seconds, so the change
        // to it is immediate. Nothing is written to disk.
        if queueStore.items.indices.contains(queueStore.index + 1), let next = queueStore.items[queueStore.index + 1].videoId {
            Task {
                guard let s = try? await stream(for: next) else { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard track?.videoId == videoId, repeatMode != .one,
                      queueStore.items.indices.contains(queueStore.index + 1), queueStore.items[queueStore.index + 1].videoId == next else { return }
                audio?.prepareNext(url: s.playURL, headers: s.headers)
                EngineLog.write("Sıradaki hazır: \(next) (ilk \(Int(AudioPlayer.standbySeconds)) sn)")
            }
        }
        // The play is reported to the account's history from ListenTracker.note, once heard.
    }

    /// The list's next page. A page whose songs were all there already (or left out) is
    /// followed by the next one, three pages at most.
    private func loadMoreQueue() async {
        guard !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        for _ in 0..<3 {
            guard let token = queueStore.continuation else { return }
            guard let more = try? await call("queueMore", ["token": token], as: WatchQueue.self) else {
                queueStore.continuation = nil
                return
            }
            // The queue may have been replaced while this was loading.
            guard queueStore.continuation == token else { return }
            let before = queueStore.items.count
            appendUpcoming(more.items)
            queueStore.continuation = more.items.isEmpty || more.continuation == token ? nil : more.continuation
            publishQueue()
            if queueStore.items.count > before { return }
        }
    }

    private func publishQueue() {
        let out = queueStore.snapshot
        if out != queue { queue = out }
        let upcoming = queueStore.hasUpcoming
        if upcoming != hasUpcoming { hasUpcoming = upcoming }
    }

    private func pushNowPlaying() {
        lastNowPlayingPush = Date()
        nowPlaying.refresh()
    }

    // MARK: - Audio callbacks

    private func audioTime(_ t: Double) {
        guard !resolving else { return }
        listenTracker.note(t, playing: track?.videoId, loggedIn: loggedIn)
        let now = Date()
        if now > seekGuard, abs(position(at: now) - t) > 0.3 {
            position = t
            positionDate = now
        }
        if now.timeIntervalSince(lastNowPlayingPush) > 5 { pushNowPlaying() }
        if now.timeIntervalSince(lastSessionSave) > 15 { saveSession() }
    }

    private func audioState(playing: Bool, buffering: Bool) {
        guard !resolving else { return }
        let now = Date()
        if playing, !buffering, let asked = playRequestedAt {
            playRequestedAt = nil
            EngineLog.write(String(format: "Ses başladı %@ (+%.1f sn)", track?.videoId ?? "?", now.timeIntervalSince(asked)))
        }
        var changed = false
        if isLoading != buffering {
            isLoading = buffering
            changed = true   // the widget's clock stops while buffering and resumes after
        }
        if now > seekGuard, let audio {
            position = audio.currentTime
            positionDate = now
        }
        if now > playGuard, isPlaying != playing {
            // Diagnostic log: the player changed the state on its own (not a click).
            EngineLog.write("Durum: oynatıcı \(playing ? "çalıyor" : "durdu")\(buffering ? " (ara belleğe alıyor)" : "")")
            isPlaying = playing
            changed = true
        }
        if changed { pushNowPlaying() }
    }

    private func audioEnded() {
        listenTracker.end(.done, track: track)
        // Sleep timer set to the end of this song: stop here. Play again goes on with the
        // next song.
        if audioSettings.endOfSongReached() {
            isPlaying = false
            isLoading = false
            pushNowPlaying()
            return
        }
        if repeatMode == .one, let audio {
            audio.seek(to: 0)
            audio.play()
            position = 0
            positionDate = Date()
            pushNowPlaying()
            if queueStore.items.indices.contains(queueStore.index) { listenTracker.begin(queueStore.items[queueStore.index], startAt: 0, radio: queueStore.isRadio) }
            return
        }
        advance()
    }

    private func audioFailed(_ message: String) {
        guard let vid = track?.videoId else { return }
        EngineLog.write("Çalma hatası \(vid) [\(currentSource)\(currentViaPlaylist ? ", liste" : "")]: \(message)")
        streams[vid] = nil
        if currentViaPlaylist, !directOnly.contains(vid) {
            // The playlist made from the file's index was refused: play the file itself,
            // from where it was.
            directOnly.insert(vid)
            startTrack(queueStore.index, startAt: position(at: Date()))
        } else if currentSource == "signed" {
            // The deciphered stream was refused: use the other route for this track.
            unsignedOnly.insert(vid)
            startTrack(queueStore.index)
        } else if retriedVideo != vid {
            // The address may simply have expired: ask for a fresh one once.
            retriedVideo = vid
            startTrack(queueStore.index)
        } else {
            skipUnplayable(message)
        }
    }

    private func advance() {
        let n = queueStore.index + 1
        if n < queueStore.items.count {
            startTrack(n)
        } else if queueStore.continuation != nil {
            isLoading = true
            Task {
                await loadMoreQueue()
                if queueStore.index + 1 < queueStore.items.count { startTrack(queueStore.index + 1) } else { finishQueue() }
            }
        } else if repeatMode == .all, !queueStore.items.isEmpty {
            startTrack(0)
        } else {
            finishQueue()
        }
    }

    private func finishQueue() {
        audio?.pause()
        audio?.seek(to: 0)
        isPlaying = false
        isLoading = false
        position = 0
        positionDate = Date()
        pushNowPlaying()
    }

    // MARK: - Transport

    func togglePlay() {
        guard track != nil, !resolving else { return }
        // Restored at launch and not loaded yet: start it where it was left.
        if let at = resumeAt, audio?.hasItem != true {
            EngineLog.write("Kullanıcı: çal (kaldığı yerden, \(Int(at)). sn)")
            failuresInARow = 0
            startTrack(queueStore.index, startAt: at)
            return
        }
        guard let audio, audio.hasItem else { return }
        position = audio.currentTime
        positionDate = Date()
        isPlaying.toggle()
        EngineLog.write("Kullanıcı: \(isPlaying ? "çal" : "duraklat")")
        playGuard = Date().addingTimeInterval(0.5)
        if isPlaying { audio.play() } else { audio.pause() }
        pushNowPlaying()
        if !isPlaying {
            listenTracker.pause()
            saveSession()
        }
    }

    func next() {
        guard track != nil else { return }
        failuresInARow = 0
        advance()
    }

    func previous() {
        guard track != nil else { return }
        if position(at: Date()) > 3 || queueStore.index == 0 {
            seek(to: 0)
        } else {
            failuresInARow = 0
            startTrack(queueStore.index - 1)
        }
    }

    func seek(to t: Double) {
        if resumeAt != nil, audio?.hasItem != true { resumeAt = max(0, t) }
        position = max(0, t)
        positionDate = Date()
        seekGuard = Date().addingTimeInterval(0.9)
        audio?.seek(to: t)
        pushNowPlaying()
    }

    /// The sleep timer ran out: the usual pause (listening reported).
    func sleepTimerPause() {
        if isPlaying { togglePlay() }
    }

    /// The player says the end is near and the next song is ready: start it, overlapping.
    private func crossfadeToNext() {
        let length = AudioSettings.crossfadeSeconds
        let n = queueStore.index + 1
        guard length > 0, isPlaying, let audio, queueStore.items.indices.contains(queueStore.index), queueStore.items.indices.contains(n),
              AudioSettings.mayCrossfade(from: queueStore.items[queueStore.index], to: queueStore.items[n],
                                repeatOne: repeatMode == .one, sleepAtEnd: audioSettings.sleepTimer == .endOfSong),
              let next = queueStore.items[n].videoId, let s = streams[next], s.expires > Date(),
              audio.preparedURL == s.playURL
        else { return }
        failuresInARow = 0
        startTrack(n, crossfade: length)
    }

    /// Quitting: the sound fades out first; `done` follows (the app waits for it).
    func fadeOutForQuit(then done: @escaping () -> Void) {
        guard isPlaying, let audio else { done(); return }
        audio.pause(then: done)
    }

    private func rate(_ status: LikeStatus) {
        likeStatus = status
        guard let id = track?.videoId else { return }
        updateLiked(id, title: track?.title, artist: track?.artist, status: status)
        if queueStore.items.indices.contains(queueStore.index) { queueStore.items[queueStore.index].like = status }
        rememberRating(id, status)
        Task { _ = try? await call("rate", ["videoId": id, "status": status.rawValue], as: Ignored.self) }
    }

    func like() {
        rate(likeStatus == .like ? .indifferent : .like)
    }

    /// YouTube Music's own "beğenmedim": the account learns from it and stops recommending
    /// the song. The app also skips it now and keeps it out of every queue it builds.
    func dislike() {
        rate(likeStatus == .dislike ? .indifferent : .dislike)
        if likeStatus == .dislike { next() }
    }

    /// Rate any song (from a list's menu), not only the one playing.
    func rate(videoId: String, status: LikeStatus) {
        if track?.videoId == videoId {
            if status == .dislike { dislike() } else { rate(status) }
            return
        }
        rememberRating(videoId, status)
        updateLiked(videoId, title: nil, artist: nil, status: status)
        Task { _ = try? await call("rate", ["videoId": videoId, "status": status.rawValue], as: Ignored.self) }
    }

    // MARK: - Is the playing song among my liked songs?
    //
    // YouTube's queue data often says nothing about a song being liked (or the song was
    // liked as its music video, under another id), so Liked Music is indexed like the
    // playlists: its video ids and "title|artist" keys, read at launch and kept in step
    // with every rating made here.

    @ObservationIgnored private var likedIndex: IndexedPlaylist?

    private func inLiked(_ videoId: String, title: String, artist: String) -> Bool {
        guard let liked = likedIndex else { return false }
        if liked.videos.contains(videoId) { return true }
        if let k = IndexedPlaylist.key(title: title, artist: artist) { return liked.keys.contains(k) }
        return false
    }

    /// A rating YouTube or the user gave wins; otherwise the song is liked when it is in
    /// Liked Music, under this id or as the same song.
    private func resolvedLike(_ like: LikeStatus?, _ info: TrackInfo) -> LikeStatus {
        if let like, like == .like || like == .dislike { return like }
        if like == nil || like == .indifferent, inLiked(info.videoId, title: info.title, artist: info.artist) { return .like }
        return .indifferent
    }

    private func updateLiked(_ videoId: String, title: String?, artist: String?, status: LikeStatus) {
        guard var liked = likedIndex else { return }
        let key = title.flatMap { t in artist.flatMap { IndexedPlaylist.key(title: t, artist: $0) } }
        if status == .like {
            liked.videos.insert(videoId)
            if let key { liked.keys.insert(key) }
        } else {
            liked.videos.remove(videoId)
            if let key { liked.keys.remove(key) }
        }
        likedIndex = liked
    }

    /// Reads Liked Music's songs (with the playlists' index, LibraryStore.rebuildIndex).
    func refreshLikedIndex() async {
        guard let d = try? await call("playlistIndex", ["playlistId": "LM"], as: PlaylistIndexData.self) else { return }
        var keys: Set<String> = []
        for t in d.tracks { if let k = IndexedPlaylist.key(title: t.t, artist: t.a) { keys.insert(k) } }
        likedIndex = IndexedPlaylist(id: "LM", title: d.title, thumbnail: nil, editable: false,
                                     videos: Set(d.tracks.map(\.v)), keys: keys)
        refreshLike()
        EngineLog.write("Beğenilenler dizini: \(d.tracks.count) şarkı")
    }

    /// Once Liked Music is read, the playing song's button catches up.
    private func refreshLike() {
        guard let t = track, queueStore.items.indices.contains(queueStore.index), queueStore.items[queueStore.index].videoId == t.videoId else { return }
        likeStatus = resolvedLike(queueStore.items[queueStore.index].like, t)
    }

    // MARK: - Disliked songs stay out of queues

    /// Observed: menus and rows that ask `isDisliked` change with it ("Undo Dislike").
    private var disliked: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "dislikedVideos") ?? [])

    func isDisliked(_ videoId: String?) -> Bool {
        videoId.map { disliked.contains($0) } ?? false
    }

    private func rememberRating(_ videoId: String, _ status: LikeStatus) {
        PageCache.shared.markStale { $0.hasPrefix("page|VLLM|") }
        ListeningLog.shared.record(ListeningLog.Rating(t: Int(Date().timeIntervalSince1970), v: videoId, s: status.rawValue))
        if status == .dislike {
            disliked.insert(videoId)
            // Take it out of what's coming up.
            if queueStore.dropUpcoming(videoId: videoId) { publishQueue() }
        } else {
            disliked.remove(videoId)
        }
        UserDefaults.standard.set(Array(disliked.suffix(2000)), forKey: "dislikedVideos")
    }

    // MARK: - Radio cleanup

    /// Radios are arranged (official versions first…) unless switched off in Ayarlar.
    private var curateRadio: Bool {
        UserDefaults.standard.object(forKey: "curateRadio") as? Bool ?? true
    }

    /// A freshly built queue: disliked songs out and, in a radio, the cleanup (QueueStore).
    private func arranged(_ q: WatchQueue, keep keepIndex: Int?) -> ([QueueEntry], Int) {
        queueStore.arranged(q, keep: keepIndex, disliked: disliked, curate: curateRadio)
    }

    /// Adds rows to the end of the queue, arranged in a radio (QueueStore).
    private func appendUpcoming(_ rows: [QueueEntry]) {
        queueStore.appendUpcoming(rows, disliked: disliked, curate: curateRadio)
    }

    // MARK: - The listener's own queue

    /// Whether anything comes after the current song (for "Sırayı Boşalt").
    private(set) var hasUpcoming = false

    /// The songs a card stands for, ready for the queue. `single`: just that song, with
    /// what its own queue gives (large cover, album, rating); otherwise an album's or
    /// playlist's songs, a few pages at most, disliked ones left out.
    func queueRows(endpoint: String, single videoId: String? = nil) async -> [QueueEntry] {
        guard let q = try? await call("watchQueue", ["endpoint": endpoint, "context": ""], as: WatchQueue.self)
        else { return [] }
        if let videoId {
            return q.items.first { $0.videoId == videoId }.map { [$0] } ?? []
        }
        var rows = q.items
        var token = q.continuation
        var pages = 0
        while let t = token, pages < 4, rows.count < 300 {
            guard let more = try? await call("queueMore", ["token": t], as: WatchQueue.self),
                  !more.items.isEmpty else { break }
            rows += more.items
            token = more.continuation == t ? nil : more.continuation
            pages += 1
        }
        var seen = Set<String>()
        return filtered(rows, keep: nil).0.filter { e in e.videoId.map { seen.insert($0).inserted } ?? false }
    }

    /// Puts songs in the queue: right after the current song (`next`, "Sıradaki Olarak
    /// Çal") or after the songs added before them ("Sıraya Ekle").
    func enqueue(_ rows: [QueueEntry], next: Bool) {
        guard let at = queueStore.enqueue(rows, next: next) else { return }
        publishQueue()
        saveSession()
        if at == queueStore.index + 1 { readyNext() }
        EngineLog.write("Kullanıcı: \(next ? "sıradaki olarak" : "sıraya") \(rows.count) şarkı eklendi (\(rows.first?.title ?? "?")\(rows.count > 1 ? "…" : ""))")
    }

    /// "Sıradan Kaldır" on a song in "Sıradaki".
    func removeFromQueue(index: Int) {
        guard let gone = queueStore.remove(at: index) else { return }
        publishQueue()
        saveSession()
        if index == queueStore.index + 1 { readyNext() }
        EngineLog.write("Kullanıcı: sıradan kaldırıldı: \(gone.title)")
    }

    /// "Sırayı Boşalt": everything after the current song goes, and nothing is filled in
    /// after it (no next page, no radio) until something new is played.
    func clearUpcoming() {
        guard let dropped = queueStore.clearUpcoming() else { return }
        audio?.discardNext()
        publishQueue()
        saveSession()
        EngineLog.write("Kullanıcı: sıra boşaltıldı (\(dropped) şarkı)")
    }

    /// The song after the current one changed: get the new one ready, as at a song's start.
    private func readyNext() {
        guard audio?.hasItem == true, let current = track?.videoId, repeatMode != .one else { return }
        guard queueStore.items.indices.contains(queueStore.index + 1), let next = queueStore.items[queueStore.index + 1].videoId else {
            audio?.discardNext()
            return
        }
        Task {
            guard let s = try? await stream(for: next), track?.videoId == current,
                  queueStore.items.indices.contains(queueStore.index + 1), queueStore.items[queueStore.index + 1].videoId == next else { return }
            audio?.prepareNext(url: s.playURL, headers: s.headers)
            EngineLog.write("Sıradaki hazır: \(next) (sıra değişti)")
        }
    }

    /// Drops disliked songs from a freshly built queue (keeping the one asked for).
    private func filtered(_ entries: [QueueEntry], keep keepIndex: Int?) -> ([QueueEntry], Int) {
        QueueStore.withoutDisliked(entries, keep: keepIndex, disliked: disliked)
    }

    func shuffle() {
        guard queueStore.shuffleUpcoming() else { return }
        publishQueue()
    }

    func cycleRepeat() {
        repeatMode = repeatMode.next
    }

    func playQueue(index: Int) {
        failuresInARow = 0
        startTrack(index)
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

extension PlaybackController: AudioSettingsHost {}
