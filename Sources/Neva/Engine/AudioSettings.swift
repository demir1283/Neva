import Foundation
import Observation

/// What the settings drive in the player (AudioPlayer; a stand-in in tests).
@MainActor
protocol AudioControls: AnyObject {
    var volume: Double { get set }
    var isMuted: Bool { get set }
    /// Seconds the songs overlap (0: off).
    var crossfade: Double { get set }
    func setGain(_ value: Float, smoothly: Bool)
    func fadeOut(over seconds: Double, then done: @escaping () -> Void)
    func cancelFade()
}

extension AudioPlayer: AudioControls {}

/// What the sleep timer needs from the engine.
@MainActor
protocol AudioSettingsHost: AnyObject {
    var isPlaying: Bool { get }
    /// The sleep timer ran out: pause the way the listener would (listening reported).
    func sleepTimerPause()
}

/// The listener's sound settings: volume and mute, the sleep timer, crossfade and volume
/// leveling. Observed on its own: YTMusic keeps one and forwards `volume`, `muted`,
/// `sleepTimer` and `sleepMinutes`, so the player bar follows this store's changes.
@MainActor @Observable
final class AudioSettings {
    /// 0…100, kept across launches.
    private(set) var volume: Double = 100
    private(set) var muted = false
    private(set) var sleepTimer: SleepTimer = .off
    /// The length picked, while a timed sleep timer runs (the panel marks it).
    private(set) var sleepMinutes: Int?

    /// The player, once there is one (the engine makes it when the first song plays).
    @ObservationIgnored weak var output: (any AudioControls)?
    @ObservationIgnored weak var host: (any AudioSettingsHost)?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    /// The playing song's loudness, for leveling it again when the setting changes.
    @ObservationIgnored private var currentLoudness: Double?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let v = defaults.object(forKey: "volume") as? Double { volume = min(100, max(0, v)) }
    }

    /// The player just made: it starts with these settings.
    func attach(_ player: any AudioControls) {
        output = player
        player.volume = volume
        player.isMuted = muted
        player.crossfade = Self.crossfadeSeconds
    }

    // MARK: Volume

    func setVolume(_ v: Double) {
        let clamped = min(100, max(0, v))
        guard abs(clamped - volume) >= 0.5 || muted else { return }
        volume = clamped
        if clamped > 0 { muted = false }
        defaults.set(clamped, forKey: "volume")
        output?.volume = clamped
        output?.isMuted = muted
    }

    func toggleMute() {
        muted.toggle()
        output?.isMuted = muted
    }

    // MARK: Sleep timer

    enum SleepTimer: Equatable {
        case off
        case at(Date)
        case endOfSong
    }

    /// The sound fades out over the timer's last seconds.
    static let sleepFade: Double = 8

    func sleep(after minutes: Int) {
        sleepTask?.cancel()
        output?.cancelFade()
        let end = Date().addingTimeInterval(Double(minutes) * 60)
        sleepTimer = .at(end)
        sleepMinutes = minutes
        sleepTask = Task { [weak self] in
            let wait = end.addingTimeInterval(-AudioSettings.sleepFade).timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            self?.fallAsleep()
        }
        EngineLog.write("Uyku zamanlayıcı: \(minutes) dk")
    }

    func sleepAtEndOfSong() {
        sleepTask?.cancel()
        sleepTask = nil
        output?.cancelFade()
        sleepTimer = .endOfSong
        sleepMinutes = nil
    }

    func cancelSleep() {
        sleepTask?.cancel()
        sleepTask = nil
        output?.cancelFade()
        sleepTimer = .off
        sleepMinutes = nil
    }

    /// A song played to its end. True when the timer was waiting for it: it is over, and
    /// the player stops there.
    func endOfSongReached() -> Bool {
        guard sleepTimer == .endOfSong else { return false }
        sleepTimer = .off
        sleepMinutes = nil
        return true
    }

    private func fallAsleep() {
        sleepTask = nil
        guard let host, host.isPlaying, let output else { sleepTimer = .off; return }
        output.fadeOut(over: Self.sleepFade) { [weak self] in
            guard let self else { return }
            if let host = self.host, host.isPlaying { host.sleepTimerPause() }
            self.sleepTimer = .off
            self.sleepMinutes = nil
        }
    }

    // MARK: Crossfade
    //
    // The crossfade button in the player bar: 0 (off), 3, 6, 9 or 12 seconds. Near
    // the end of a song the player offers the change (the next song must already be
    // waiting in its standby player); it happens only where the songs aren't meant to run
    // into each other or the listener wants a clean stop.

    static let crossfadeKey = "crossfadeSeconds"
    static let crossfadeChoices = [0, 3, 6, 9, 12]
    static var crossfadeSeconds: Double { Double(UserDefaults.standard.integer(forKey: crossfadeKey)) }

    /// Whether the change from `current` to `next` may overlap: not when one song repeats,
    /// when the sleep timer waits for this song's end, into or out of a long set (sets are
    /// mixes of their own), with very short songs, or between consecutive songs of the same
    /// album (live and DJ albums run into each other as recorded).
    nonisolated static func mayCrossfade(from current: QueueEntry, to next: QueueEntry,
                                         repeatOne: Bool, sleepAtEnd: Bool) -> Bool {
        guard !repeatOne, !sleepAtEnd, current.videoId != nil, next.videoId != nil else { return false }
        if QueueCurator.isSet(current) || QueueCurator.isSet(next) { return false }
        if (current.seconds > 0 && current.seconds < 30) || (next.seconds > 0 && next.seconds < 30) { return false }
        if let album = current.album?.id, !album.isEmpty, album == next.album?.id { return false }
        return true
    }

    /// The setting changed: applies from the current song on.
    func crossfadeChanged() {
        output?.crossfade = Self.crossfadeSeconds
        EngineLog.write("Geçiş ayarı: \(Int(Self.crossfadeSeconds)) sn")
    }

    // MARK: Volume leveling
    //
    // YouTube measures every song's loudness; `loudnessDb` is how far it is above its
    // reference level. Every song is brought to a target 6 dB below that reference: most
    // songs measure between about −9 and +2 dB, so nearly all of them can be turned down
    // to the same level (the player can't turn a song up past its own level; the few
    // quieter than the target stay as they are). The whole app is somewhat quieter;
    // the volume slider makes up for it once. Settings → Listening turns it off.

    nonisolated static var levelingOn: Bool { UserDefaults.standard.object(forKey: "normalizeVolume") as? Bool ?? true }

    /// The level every song is brought to, in dB relative to YouTube's reference.
    nonisolated static let levelTarget: Double = -6

    nonisolated static func gain(for loudnessDb: Double?) -> Float {
        guard levelingOn else { return 1 }
        // A song without a measurement counts as being at the reference level.
        let over = (loudnessDb ?? 0) - levelTarget
        guard over > 0 else { return 1 }
        return Float(pow(10, -over / 20))
    }

    /// A song starts: its gain, and its loudness kept for a later change of the setting.
    func gain(forSong loudnessDb: Double?) -> Float {
        currentLoudness = loudnessDb
        return Self.gain(for: loudnessDb)
    }

    /// The setting changed: the playing song eases to its new level.
    func levelingChanged() {
        output?.setGain(Self.gain(for: currentLoudness), smoothly: true)
    }
}
