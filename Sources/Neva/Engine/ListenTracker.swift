import Foundation
import Observation

/// One of the data script's commands, called by name (YTMusic.call: after start-up, with
/// errors logged). The engine's parts that need the script reach it through this.
@MainActor
protocol CommandSource: AnyObject {
    func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T
}

/// How a play ended: by itself, skipped, or stopped (the app quit).
enum ListenEnd: String {
    case done, skip, stop
}

/// One play as it goes: how much of it was really heard, and the stretches still to be
/// reported to YouTube. A plain value; `ListenTracker` keeps the current one.
struct ListenProgress {
    let videoId: String
    let entry: QueueEntry
    let radio: Bool
    var heard: Double = 0
    var lastPos: Double
    var segmentStart: Double
    /// YouTube's report for this play, once opened ("trackStart").
    var session: String? = nil
    var requested = false
    var lastFlush = Date()

    init(videoId: String, entry: QueueEntry, radio: Bool, startAt: Double) {
        self.videoId = videoId
        self.entry = entry
        self.radio = radio
        lastPos = startAt
        segmentStart = startAt
    }

    /// A stretch heard, to report to YouTube: from `st` to `et`, in seconds.
    struct Stretch: Equatable {
        let session: String
        let st: Double
        let et: Double
    }

    /// Closes the stretch heard since the last report, once YouTube's report is open.
    /// Nothing under a second is reported.
    mutating func flush(to end: Double, now: Date = Date()) -> Stretch? {
        guard let session else { return nil }
        let st = segmentStart
        let et = max(st, end)
        segmentStart = et
        lastFlush = now
        guard et - st >= 1 else { return nil }
        return Stretch(session: session, st: st, et: et)
    }

    /// A position update: steps of normal playback count as heard; a jump (a seek) closes
    /// the stretch heard before it, and a new one starts where it landed.
    mutating func note(_ t: Double) -> Stretch? {
        var closed: Stretch?
        let step = t - lastPos
        if step > 0 && step < 1.6 {
            heard += step
        } else if abs(step) >= 1.6 {
            closed = flush(to: lastPos)
            segmentStart = t
        }
        lastPos = t
        return closed
    }

    /// Heard long enough (10 seconds) for YouTube's report to be opened.
    var wantsReport: Bool { !requested && heard >= 10 }

    /// A minute since the last report: time for the next.
    func reportDue(now: Date = Date()) -> Bool {
        session != nil && now.timeIntervalSince(lastFlush) >= 60
    }

    /// Played to its end (or to within five seconds of it).
    func finished(_ how: ListenEnd, length: Double) -> Bool {
        how == .done || (length > 0 && lastPos >= length - 5)
    }
}

/// The listening of the songs played: the account's history on YouTube (opened once a
/// song has been heard for 10 seconds, then the stretches heard each minute) and the app's
/// own listening history (ListeningLog), one line per play.
///
/// Observed on its own: `listenCount` (YTMusic forwards it) rebuilds the home page every
/// few songs heard.
@MainActor @Observable
final class ListenTracker {
    /// Songs heard properly since launch (half a minute, or to the end).
    private(set) var listenCount = 0

    @ObservationIgnored weak var source: (any CommandSource)?
    @ObservationIgnored private var listen: ListenProgress?

    /// A play starts (a song without a video id isn't tracked).
    func begin(_ e: QueueEntry, startAt: Double, radio: Bool) {
        guard let vid = e.videoId else { listen = nil; return }
        listen = ListenProgress(videoId: vid, entry: e, radio: radio, startAt: startAt)
    }

    /// Called with each position update of the song `playing`: counts what was heard,
    /// notices seeks, and reports to YouTube when signed in.
    func note(_ t: Double, playing: String?, loggedIn: Bool) {
        guard var l = listen, playing == l.videoId else { return }
        if let stretch = l.note(t) { report(stretch) }   // a seek: what was heard before it
        if l.wantsReport, loggedIn {
            l.requested = true
            let vid = l.videoId
            Task {
                let ticket = try? await source?.call("trackStart", ["videoId": vid], as: ListenTicket.self)
                if listen?.videoId == vid { listen?.session = ticket?.session }
            }
        }
        if l.reportDue(), let stretch = l.flush(to: t) { report(stretch) }
        listen = l
    }

    /// Paused: what was heard so far is reported.
    func pause() {
        guard var l = listen else { return }
        if let stretch = l.flush(to: l.lastPos) { report(stretch) }
        listen = l
    }

    /// The play is over: last report to YouTube, one line in the listening history.
    /// `track`: the song playing, when it is still this one (for its title and length).
    func end(_ how: ListenEnd, track: TrackInfo?) {
        guard var l = listen else { return }
        listen = nil
        let info = track?.videoId == l.videoId ? track : nil
        let length = info?.duration ?? l.entry.seconds
        let finished = l.finished(how, length: length)
        if let stretch = l.flush(to: finished && length > 0 ? length : l.lastPos) { report(stretch) }
        // A song skipped before a second of it played wasn't a judgement on it.
        guard l.heard >= 1 else { return }
        let artists = l.entry.artists ?? []
        let names = artists.isEmpty ? [l.entry.subtitle.components(separatedBy: " • ").first ?? ""] : artists.map(\.name)
        ListeningLog.shared.record(ListeningLog.Play(
            t: Int(Date().timeIntervalSince1970), v: l.videoId, ti: info?.title ?? l.entry.title,
            ar: names, ai: artists.map(\.id), ty: l.entry.videoType, len: Int(length.rounded()),
            heard: Int(l.heard.rounded()), at: Int(l.lastPos.rounded()),
            end: finished ? "done" : how.rawValue, src: l.radio ? "radio" : "list",
            th: l.entry.art ?? l.entry.thumbnail))
        // Heard properly (half a minute, or to the end): counts towards rebuilding the home
        // page; the history page changes either way.
        if finished || l.heard >= 30 { listenCount += 1 }
        PageCache.shared.markStale { $0.hasPrefix("page|FEmusic_history|") }
    }

    private func report(_ s: ListenProgress.Stretch) {
        Task { _ = try? await source?.call("trackWatch", ["session": s.session, "st": s.st, "et": s.et], as: Ignored.self) }
    }
}
