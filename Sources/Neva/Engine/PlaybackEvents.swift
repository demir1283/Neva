import Foundation

@MainActor
protocol PlaybackEventHost: AnyObject {
    func playbackTick(_ seconds: Double, now: Date)
    func pushNowPlaying()
    func startTrack(_ index: Int, startAt: Double, crossfade: Double)
    func advance()
}

/// Owns the lazy player and translates its callbacks into playback transitions.
@MainActor
final class PlaybackEvents {
    weak var host: (any PlaybackEventHost)?
    private(set) var audio: AudioPlayer?
    let recovery = PlaybackRecovery()
    private let state: PlaybackState
    private let queues: QueueCoordinator
    private let streams: StreamStore
    private let audioSettings: AudioSettings
    private let listenTracker: ListenTracker

    init(state: PlaybackState, queues: QueueCoordinator, streams: StreamStore,
         audioSettings: AudioSettings, listenTracker: ListenTracker) {
        self.state = state
        self.queues = queues
        self.streams = streams
        self.audioSettings = audioSettings
        self.listenTracker = listenTracker
    }

    func ensureAudio() -> AudioPlayer {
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
        a.onFailed = { [weak self] error in self?.audioFailed(error) }
        a.onCrossfade = { [weak self] in self?.crossfadeToNext() }
        audio = a
        return a
    }

    private func audioTime(_ seconds: Double) {
        guard !state.resolving else { return }
        let now = Date()
        state.tick(seconds, now: now)
        host?.playbackTick(seconds, now: now)
    }

    func audioState(playing: Bool, buffering: Bool) {
        // A resolved address may still fail in AVPlayer. Only actual playback
        // ends the failure streak. Ignore delayed callbacks from a failed item.
        if playing, !buffering, state.awaitingPlayback { recovery.reset() }
        if state.update(playing: playing, buffering: buffering, time: audio?.currentTime) {
            host?.pushNowPlaying()
        }
    }

    private func audioEnded() {
        guard !state.resolving else { return }
        listenTracker.end(.done, track: state.track)
        if audioSettings.endOfSongReached() {
            state.stop(rewind: false)
            host?.pushNowPlaying()
            return
        }
        if state.repeatMode == .one, let audio {
            audio.seek(to: 0)
            audio.play()
            state.setPosition(0)
            host?.pushNowPlaying()
            if queues.store.items.indices.contains(queues.store.index) {
                listenTracker.begin(queues.store.items[queues.store.index], startAt: 0)
            }
            return
        }
        host?.advance()
    }

    private func audioFailed(_ error: NSError?) {
        guard !state.resolving, let vid = state.track?.videoId else { return }
        let message = error?.localizedDescription ?? M.t("Çalınamadı", "Couldn't play")
        let network = error.map { PlaybackRecovery.isTransient($0) } ?? false
        let route = streams.recovery(for: vid, message: message, networkFailure: network)
        if network && route == .skip {
            suspend(message, at: state.position(at: Date()))
        } else {
            handleFailure(message, route: route)
        }
    }

    func handleFailure(_ reason: String, route: StreamStore.Recovery = .skip) {
        let position = state.position(at: Date())
        let action = recovery.action(for: route, position: position,
                                     hasUpcoming: queues.store.hasUpcoming || queues.store.continuation != nil)
        if case .retry(let offset) = action {
            host?.startTrack(queues.store.index, startAt: offset, crossfade: 0)
            return
        }
        EngineLog.write("Çalınamadı \(state.track?.videoId ?? "?"): \(reason)")
        if action == .stop {
            suspend(reason, at: position)
        } else {
            state.failed(reason)
            recovery.scheduleAdvance { [weak self] in self?.host?.advance() }
        }
    }

    /// Leave the same item selected. Play will request a fresh address at this offset.
    func suspend(_ reason: String, at position: Double) {
        recovery.cancelAdvance()
        audio?.stop()
        listenTracker.end(.stop, track: state.track)
        state.suspendAfterFailure(reason, at: position)
        host?.pushNowPlaying()
    }

    /// The player says the end is near and the next song is ready: start it, overlapping.
    private func crossfadeToNext() {
        let length = AudioSettings.crossfadeSeconds
        let n = queues.store.index + 1
        guard length > 0, !state.resolving, state.isPlaying, let audio, queues.store.items.indices.contains(queues.store.index), queues.store.items.indices.contains(n),
              AudioSettings.mayCrossfade(from: queues.store.items[queues.store.index], to: queues.store.items[n],
                                repeatOne: state.repeatMode == .one, sleepAtEnd: audioSettings.sleepTimer == .endOfSong),
              let next = queues.store.items[n].videoId, let s = streams.cached(next),
              audio.preparedURL == s.playURL
        else { return }
        recovery.reset()
        host?.startTrack(n, startAt: 0, crossfade: length)
    }
}
