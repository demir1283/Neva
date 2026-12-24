import Foundation
import Observation

/// How a play ended: by itself, skipped, or stopped (the app quit).
enum ListenEnd {
    case done, skip, stop
}

/// One play as it goes: how much of it was really heard, and the stretches still to be
/// reported to YouTube. A plain value; `ListenTracker` keeps the current one.
struct ListenProgress {
    let playID = UUID()
    let videoId: String
    let entry: QueueEntry
    var heard: Double = 0
    var lastPos: Double
    var segmentStart: Double
    /// YouTube's report for this play, once opened ("trackStart").
    var session: String? = nil
    var requested = false
    var lastFlush = Date()

    init(videoId: String, entry: QueueEntry, startAt: Double) {
        self.videoId = videoId
        self.entry = entry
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
/// song has been heard for 10 seconds, then the stretches heard each minute). Nothing of it
/// is kept on this Mac.
///
/// Observed on its own: `listenCount` (YTMusic forwards it) rebuilds the home page every
/// few songs heard.
@MainActor @Observable
final class ListenTracker {
    /// Songs heard properly since launch (half a minute, or to the end).
    private(set) var listenCount = 0

    @ObservationIgnored private let source: any CommandSource
    @ObservationIgnored private var listen: ListenProgress?
    @ObservationIgnored private var accountEpoch = 0

    init(source: any CommandSource) {
        self.source = source
    }

    func resetAccount(track: TrackInfo?) {
        accountEpoch += 1
        listen?.session = nil
        end(.stop, track: track)
        listenCount = 0
    }

    /// A play starts (a song without a video id isn't tracked).
    func begin(_ e: QueueEntry, startAt: Double) {
        guard let vid = e.videoId else { listen = nil; return }
        listen = ListenProgress(videoId: vid, entry: e, startAt: startAt)
    }

    /// Called with each position update of the song `playing`: counts what was heard,
    /// notices seeks, and reports to YouTube when signed in.
    func note(_ t: Double, playing: String?, loggedIn: Bool) {
        guard var l = listen, playing == l.videoId else { return }
        if let stretch = l.note(t) { report(stretch) }   // a seek: what was heard before it
        if l.wantsReport, loggedIn {
            l.requested = true
            let vid = l.videoId
            let playID = l.playID
            Task {
                guard listen?.playID == playID else { return }
                let ticket = try? await source.call("trackStart", ["videoId": vid], as: ListenTicket.self)
                if listen?.playID == playID { listen?.session = ticket?.session }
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

    /// The play is over: last report to YouTube. `track`: the song playing, when it is still
    /// this one (for its length).
    func end(_ how: ListenEnd, track: TrackInfo?) {
        guard var l = listen else { return }
        listen = nil
        let info = track?.videoId == l.videoId ? track : nil
        let length = info?.duration ?? l.entry.seconds
        let finished = l.finished(how, length: length)
        if let stretch = l.flush(to: finished && length > 0 ? length : l.lastPos) { report(stretch) }
        // Skipped before a second of it played: not a play.
        guard l.heard >= 1 else { return }
        // Heard properly (half a minute, or to the end): counts towards rebuilding the home
        // page; the history page changes either way.
        if finished || l.heard >= 30 { listenCount += 1 }
        PageCache.shared.markStale { $0.hasPrefix("page|FEmusic_history|") }
    }

    private func report(_ s: ListenProgress.Stretch) {
        let epoch = accountEpoch
        Task {
            guard epoch == accountEpoch else { return }
            _ = try? await source.call("trackWatch", ["session": s.session, "st": s.st, "et": s.et], as: Ignored.self)
        }
    }
}
