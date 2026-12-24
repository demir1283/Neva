import Foundation

/// One session per controller. No track identifiers, URLs or account data.
@MainActor
final class PlaybackMetrics {
    typealias Instant = ContinuousClock.Instant
    enum Kind: String { case selection, next, previous, automatic, crossfade, queue, resume, retry }
    enum Stage: String, CaseIterable { case endpoint, queue, stream, address, hls, load, ready, playing, progress }
    enum Outcome: String { case completed, cancelled, failed }

    private let log: (String) -> Void
    private var active: Attempt?
    private var lastManual: Instant?
    private var samples: [String: [Double]] = [:]
    private var sequence = 0

    init(log: @escaping (String) -> Void = EngineLog.write) { self.log = log }

    func reset() {
        cancel()
        lastManual = nil
        samples.removeAll()
    }

    func cancel() { active?.finish(.cancelled) }

    func begin(_ kind: Kind, at start: Instant = .now) -> Attempt {
        cancel()
        var rapid = false
        if [.selection, .queue, .next, .previous].contains(kind) {
            if let lastManual {
                let gap = lastManual.duration(to: start)
                rapid = gap >= .zero && gap < .seconds(1)
            }
            lastManual = start
        }
        sequence += 1
        let attempt = Attempt(owner: self, id: sequence, kind: kind, rapid: rapid, start: start)
        active = attempt
        return attempt
    }

    // Nearest rank over the last 100 successful starts of the same kind.
    private func record(_ attempt: Attempt, _ outcome: Outcome) {
        guard active === attempt else { return }
        active = nil
        let group = "\(attempt.kind.rawValue) rapid=\(attempt.rapid) cache=\(attempt.cached) prepared=\(attempt.prepared) playlist=\(attempt.playlist)"
        var line = "PlaybackMetrics id=\(attempt.id) kind=\(group) outcome=\(outcome.rawValue)"
        for stage in Stage.allCases {
            if let value = attempt.times[stage] {
                line += " \(stage.rawValue)Ms=\(Int(value.rounded()))"
            }
        }
        if outcome == .completed, let progress = attempt.times[.progress] {
            var values = samples[group] ?? []
            if values.count == 100 { values.removeFirst() }
            values.append(progress)
            samples[group] = values
            let sorted = values.sorted()
            func rank(_ p: Int) -> Int { Int(sorted[(p * sorted.count - 1) / 100].rounded()) }
            line += " n=\(values.count) progressP50Ms=\(rank(50)) progressP95Ms=\(rank(95))"
        }
        log(line)
    }

    @MainActor
    final class Attempt {
        private weak var owner: PlaybackMetrics?
        let id: Int
        let kind: Kind
        let rapid: Bool
        let start: Instant
        var cached = false
        var playlist = false
        var prepared = false
        private(set) var times: [Stage: Double] = [:]
        private(set) var finished = false

        init(owner: PlaybackMetrics, id: Int, kind: Kind, rapid: Bool, start: Instant) {
            self.owner = owner
            self.id = id
            self.kind = kind
            self.rapid = rapid
            self.start = start
        }

        // All offsets use the same monotonic clock. A shared fetch may predate selection.
        func mark(_ stage: Stage, at instant: Instant = .now) {
            guard !finished, times[stage] == nil else { return }
            let delta = start.duration(to: max(start, instant)).components
            times[stage] = Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15
            if times[.playing] != nil && times[.progress] != nil { finish(.completed) }
        }

        func finish(_ outcome: Outcome) {
            guard !finished else { return }
            finished = true
            owner?.record(self, outcome)
        }
    }
}
