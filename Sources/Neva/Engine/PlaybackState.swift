import Foundation
import Observation

/// The observable playback clock. Player callbacks may lag behind a click or seek.
@MainActor @Observable
final class PlaybackState {
    @ObservationIgnored private var storedTrack: TrackInfo?

    // Full metadata observers and per-video observers share one source of truth.
    // Key paths include their subscript argument, so repeated rows for a video
    // are invalidated together without keeping a separate registry of rows.
    private subscript(current id: String?) -> Bool {
        access(keyPath: \PlaybackState[current: id])
        return id != nil && storedTrack?.videoId == id
    }

    func isCurrent(_ videoID: String?) -> Bool {
        videoID != nil && self[current: videoID]
    }

    private(set) var track: TrackInfo? {
        get {
            access(keyPath: \.track)
            return storedTrack
        }
        set {
            guard newValue != storedTrack else { return }
            let previous = storedTrack?.videoId
            let next = newValue?.videoId
            withMutation(keyPath: \.track) {
                guard previous != next else {
                    storedTrack = newValue
                    return
                }
                withMutation(keyPath: \PlaybackState[current: previous]) {
                    withMutation(keyPath: \PlaybackState[current: next]) {
                        storedTrack = newValue
                    }
                }
            }
        }
    }

    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var position: Double = 0
    private(set) var positionDate = Date()
    private(set) var streamInfo = ""
    var repeatMode: RepeatMode = .off

    @ObservationIgnored private(set) var resolving = false
    @ObservationIgnored private(set) var resumeAt: Double?
    @ObservationIgnored private var playGuard = Date.distantPast
    @ObservationIgnored private var seekGuard = Date.distantPast
    @ObservationIgnored private var playRequestedAt: Date?

    var awaitingPlayback: Bool { playRequestedAt != nil && !resolving }

    func resetAccount() {
        track = nil
        resolving = false
        resumeAt = nil
        streamInfo = ""
        playGuard = .distantPast
        seekGuard = .distantPast
        playRequestedAt = nil
        stop(rewind: true)
    }

    func restore(_ info: TrackInfo, at saved: Double) {
        track = info
        let start = info.duration > 0 && saved >= info.duration - 2 ? 0 : max(0, saved)
        setPosition(start)
        resumeAt = start
        isPlaying = false
        isLoading = false
        streamInfo = ""
    }

    func beginLoading() {
        resolving = true
        isLoading = true
    }

    func start(_ info: TrackInfo, at offset: Double, requested: Date) {
        track = info
        resumeAt = nil
        playRequestedAt = requested
        setPosition(offset)
        isPlaying = true
        beginLoading()
    }

    func streamReady(_ stream: ResolvedStream) {
        if let info = track, info.duration <= 0, stream.duration > 0 {
            track = TrackInfo(videoId: info.videoId, title: info.title, artist: info.artist, album: info.album,
                              artwork: info.artwork, duration: stream.duration.rounded(.down), links: info.links)
        }
        streamInfo = stream.label + (stream.source == "signed" ? M.t(" · hesabınla", " · with your account") : "")
        resolving = false
    }

    func failed(_ reason: String, loadingQueue: Bool = false) {
        resolving = false
        playRequestedAt = nil
        if loadingQueue { isLoading = false }
        streamInfo = M.t("Çalınamadı: \(reason)", "Couldn't play: \(reason)")
    }

    func suspendAfterFailure(_ reason: String, at offset: Double) {
        failed(reason)
        stop(rewind: false)
        resumeAt = offset.isFinite ? max(0, offset) : 0
        setPosition(resumeAt ?? 0)
    }

    func setPaging(_ loading: Bool) {
        if !resolving { isLoading = loading }
    }

    func stop(rewind: Bool) {
        isPlaying = false
        isLoading = false
        if rewind { setPosition(0) }
    }

    func setPosition(_ seconds: Double, now: Date = Date()) {
        position = seconds
        positionDate = now
    }

    func toggle(at seconds: Double, now: Date = Date()) {
        setPosition(seconds, now: now)
        isPlaying.toggle()
        playGuard = now.addingTimeInterval(0.5)
    }

    func seek(to seconds: Double, hasItem: Bool, now: Date = Date()) {
        let target = max(0, seconds)
        if resumeAt != nil, !hasItem { resumeAt = target }
        setPosition(target, now: now)
        seekGuard = now.addingTimeInterval(0.9)
    }

    /// Smoothly interpolated playback position for the progress bar.
    func position(at date: Date) -> Double {
        guard isPlaying, !isLoading else { return position }
        let p = position + date.timeIntervalSince(positionDate)
        if let d = track?.duration, d > 0 { return min(p, d) }
        return p
    }

    func tick(_ seconds: Double, now: Date) {
        guard !resolving, !awaitingPlayback, now > seekGuard, abs(position(at: now) - seconds) > 0.3 else { return }
        setPosition(seconds, now: now)
    }

    /// Returns whether Now Playing needs a new rate or buffering state.
    func update(playing: Bool, buffering: Bool, time: @autoclosure () -> Double?, now: Date = Date()) -> Bool {
        guard !resolving else { return false }
        if playing, !buffering, let asked = playRequestedAt {
            playRequestedAt = nil
            EngineLog.write(String(format: "Ses başladı %@ (+%.1f sn)", track?.videoId ?? "?", now.timeIntervalSince(asked)))
        }
        var changed = false
        if isLoading != buffering {
            isLoading = buffering
            changed = true   // the widget's clock stops while buffering and resumes after
        }
        if !awaitingPlayback, now > seekGuard, let seconds = time(), seconds.isFinite {
            setPosition(seconds, now: now)
        }
        if now > playGuard, isPlaying != playing {
            // Diagnostic log: the player changed the state on its own (not a click).
            EngineLog.write("Durum: oynatıcı \(playing ? "çalıyor" : "durdu")\(buffering ? " (ara belleğe alıyor)" : "")")
            isPlaying = playing
            changed = true
        }
        return changed
    }
}
