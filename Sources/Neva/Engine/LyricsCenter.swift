import Foundation
import Observation

/// Build schedule marks once per payload. Seeking still uses the original timestamps.
struct LyricsTiming {
    private static let lead = 0.25
    let marks: [Double]

    init(lines: [LyricLine] = []) {
        marks = lines.map { $0.time - Self.lead }
    }

    init(entries: [SetlistEntry]) {
        marks = entries.compactMap { $0.t >= 0 ? $0.t - Self.lead : nil }
    }

    static func current(in lines: [LyricLine], at position: Double) -> Int {
        let cutoff = position + lead
        return lines.lastIndex { $0.time <= cutoff } ?? -1
    }

    static func current(in entries: [SetlistEntry], at position: Double) -> Int {
        let cutoff = position + lead
        return entries.lastIndex { $0.t >= 0 && $0.t <= cutoff } ?? -1
    }

    static func scrollTarget(_ current: Int) -> Int { max(current, 0) }
}

/// Lyrics of the current track, loaded once per track as soon as it starts (whether or
/// not the panel is open), so the player bar knows if there are any before you click.
@MainActor
@Observable
final class LyricsCenter {
    static let shared = LyricsCenter()

    enum State { case idle, loading, available, none }

    private(set) var videoId: String?
    private(set) var state: State = .idle
    private(set) var timing = LyricsTiming()
    private(set) var synced: [LyricLine] = []
    private(set) var plain: [String] = []
    /// A long set's songs (from its chapters, description or comments), shown like lyrics.
    private(set) var setlist: [SetlistEntry] = []
    private(set) var setlistSource: String? = nil
    /// The list's page elsewhere (1001Tracklists), opened from the line under the list.
    private(set) var setlistLink: URL? = nil
    var hasSetlist: Bool { !setlist.isEmpty }

    func available(for id: String?) -> Bool {
        id != nil && id == videoId && state == .available
    }

    func load(_ track: TrackInfo?) async {
        if let track, videoId == track.videoId, state == .available || state == .none { return }
        videoId = track?.videoId
        timing = LyricsTiming()
        synced = []
        plain = []
        setlist = []
        setlistSource = nil
        setlistLink = nil
        guard let t = track else { state = .idle; return }
        state = .loading
        let e = YTMusic.shared
        // Wait for the real duration (it can be 0 for a moment after a track starts).
        for _ in 0..<20 where (e.track?.duration ?? 0) <= 0 {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard !Task.isCancelled, e.track?.videoId == t.videoId else { return }
        let cur = e.track ?? t
        var s: [LyricLine] = []
        var p: [String] = []
        // A set longer than 15 minutes: its songs, a moment after it starts.
        if cur.duration >= 15 * 60 {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, e.track?.videoId == t.videoId else { return }
            if let list = await e.tracklist(videoId: t.videoId, duration: cur.duration), list.entries.count >= 3 {
                guard !Task.isCancelled, videoId == t.videoId else { return }
                timing = LyricsTiming(entries: list.entries)
                setlist = list.entries
                setlistLink = list.link.flatMap(URL.init(string:)).flatMap { Self.isSetlistLink($0) ? $0 : nil }
                setlistSource = list.sourceLabel
                state = .available
                return
            }
        }
        if cur.duration > 0, cur.duration < 15 * 60,
           let lines = await SyncedLyricsService.fetch(videoId: t.videoId, title: cur.title,
                                                      artist: cur.artist, duration: cur.duration) {
            s = lines
        } else {
            let l = try? await e.lyrics(videoId: t.videoId)
            p = (l?.text ?? "").components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        guard !Task.isCancelled, videoId == t.videoId else { return }
        apply(s, p)
    }

    private func apply(_ s: [LyricLine], _ p: [String]) {
        timing = LyricsTiming(lines: s)
        synced = s
        plain = p
        state = s.isEmpty && p.isEmpty ? .none : .available
    }
}

extension LyricsCenter {
    /// A set list's page on 1001Tracklists, over HTTPS: the only address the set list's
    /// "From 1001Tracklists" link opens.
    nonisolated static func isSetlistLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "www.1001tracklists.com"
            && url.path.hasPrefix("/tracklist/")
    }
}
