import Foundation

/// What was played and liked says about taste: a score per song and per artist, built fresh
/// each time it's needed (nothing derived is stored). The app makes it from YouTube Music's
/// history and liked songs (YTMusic.taste); no record of its own is kept on this Mac.
///
/// Per play: finished (or a set heard for 10+ minutes) counts +1, a skip within the first
/// 30 seconds −1, anything in between by how much was heard. Likes add, dislikes take a
/// song out. Older plays count less (half as much after 30 days).
struct ListeningProfile {
    /// One play.
    struct Play {
        let t: Int           // when (Unix time)
        let v: String        // videoId
        let ti: String       // title
        let ar: [String]     // artist names
        let ai: [String]     // artist ids
        let ty: String?      // YouTube's type: ATV (song), OMV (music video), UGC (upload)…
        let len: Int         // length, seconds
        let heard: Int       // seconds heard
        let end: String      // "done" (finished), "skip" or "stop"
        var th: String? = nil // cover
    }

    /// A like / dislike / removed rating.
    struct Rating {
        let t: Int
        let v: String
        let s: String        // LIKE, DISLIKE, INDIFFERENT
    }

    struct Track {
        let videoId: String
        var title: String
        var artists: [String]
        var artistIds: [String]
        var type: String?
        var cover: String?
        var length: Double
        var score: Double = 0
        var plays = 0
        var finished = 0
        var earlySkips = 0
        var last: Int = 0
        var disliked = false

        var isSet: Bool { length >= QueueCurator.setSeconds }
    }

    private(set) var tracks: [String: Track] = [:]
    /// Normalised artist / channel name → score.
    private(set) var artistScores: [String: Double] = [:]
    private(set) var artistNames: [String: String] = [:]
    private(set) var playCount = 0
    /// Normalised artist name → seconds heard, all time.
    private(set) var artistSeconds: [String: Double] = [:]

    /// Keep only IDs into the final track table. Long sets can represent an
    /// artist in listening history, but cannot start an artist mix.
    private struct ArtistSelection {
        var best: String
        var bestSong: String?
    }
    private var artistIndex: [String: ArtistSelection] = [:]

    /// Too little history to shape anything yet.
    var isEmpty: Bool { playCount < 8 }

    static let halfLifeDays: Double = 30

    init(plays: [Play], ratings: [Rating], now: Date) {
        let nowT = now.timeIntervalSince1970
        func weight(_ t: Int) -> Double {
            pow(0.5, max(0, nowT - Double(t)) / 86_400 / Self.halfLifeDays)
        }
        for p in plays {
            var tr = tracks[p.v] ?? Track(videoId: p.v, title: p.ti, artists: p.ar, artistIds: p.ai,
                                          type: p.ty, cover: p.th, length: Double(p.len))
            tr.title = p.ti
            if !p.ar.isEmpty { tr.artists = p.ar; tr.artistIds = p.ai }
            if let th = p.th { tr.cover = th }
            if p.len > 0 { tr.length = Double(p.len) }
            tr.plays += 1
            tr.last = max(tr.last, p.t)
            let w = weight(p.t)
            let length = Double(max(p.len, 1))
            let heard = Double(p.heard)
            let fraction = min(1, heard / length)
            let isSet = Double(p.len) >= QueueCurator.setSeconds
            if p.end == "done" || fraction >= 0.8 || (isSet && heard >= 600) {
                tr.score += w
                tr.finished += 1
            } else if p.end == "skip" && heard < 30 {
                tr.score -= w
                tr.earlySkips += 1
            } else {
                tr.score += (fraction - 0.3) * w
            }
            tracks[p.v] = tr
            for name in p.ar.prefix(2) {
                artistSeconds[Self.key(name), default: 0] += heard
            }
        }
        // Ratings are states. Only the last choice for a song affects its score.
        var rated = Set<String>()
        for r in ratings.reversed() where rated.insert(r.v).inserted {
            guard var tr = tracks[r.v] else { continue }
            switch r.s {
            case "LIKE": tr.score += 2 * weight(r.t); tr.disliked = false
            case "DISLIKE": tr.disliked = true
            default: tr.disliked = false
            }
            tracks[r.v] = tr
        }
        playCount = plays.count
        for tr in tracks.values where !tr.disliked {
            for name in tr.artists.prefix(2) {
                let key = Self.key(name)
                // Match max(by:) on the same tracks.values traversal, retaining the
                // first equal score. Listening time includes even an empty key.
                var selection = artistIndex[key] ?? ArtistSelection(best: tr.videoId)
                if let current = tracks[selection.best], current.score < tr.score {
                    selection.best = tr.videoId
                }
                if !tr.isSet, (selection.bestSong.flatMap { tracks[$0]?.score } ?? -.infinity) < tr.score {
                    selection.bestSong = tr.videoId
                }
                artistIndex[key] = selection
                guard !key.isEmpty else { continue }
                artistScores[key, default: 0] += tr.score
                if artistNames[key] == nil { artistNames[key] = name }
            }
        }
    }

    /// Artist and channel names compared loosely ("ARTBAT - Topic", "ArtbatVEVO" → "artbat").
    static func key(_ name: String) -> String {
        var n = QueueCurator.normalize(name)
        for suffix in [" topic", " vevo", "vevo", " official", " music"] where n.hasSuffix(suffix) && n.count > suffix.count + 1 {
            n = String(n.dropLast(suffix.count))
        }
        return n.trimmingCharacters(in: .whitespaces)
    }

    /// How much the history likes this artist or channel (0 when unknown).
    func affinity(_ name: String) -> Double {
        artistScores[Self.key(name)] ?? 0
    }

    /// Songs to leave out: disliked, or skipped early again and again and never finished.
    func isUnwanted(_ videoId: String?) -> Bool {
        guard let v = videoId, let tr = tracks[v] else { return false }
        return tr.disliked || (tr.earlySkips >= 2 && tr.finished == 0)
    }

    /// Well-liked songs and sets, best first.
    func favourites(limit: Int) -> [Track] {
        tracks.values
            .filter { !$0.disliked && $0.score >= 0.8 }
            .sorted { ($0.score, $0.last) > ($1.score, $1.last) }
            .prefix(limit)
            .map { $0 }
    }

    /// Artists listened to most, with their best song (to start a mix from).
    func topArtists(limit: Int) -> [(name: String, seed: Track)] {
        let ranked = artistScores.filter { $0.value >= 1 }.sorted { $0.value > $1.value }
        var out: [(name: String, seed: Track)] = []
        for (key, _) in ranked {
            if let id = artistIndex[key]?.bestSong, let best = tracks[id], let name = artistNames[key] {
                out.append((name: name, seed: best))
            }
            if out.count == limit { break }
        }
        return out
    }

    /// Seconds spent listening to this artist (0 when unknown).
    func listened(_ name: String) -> Double {
        artistSeconds[Self.key(name)] ?? 0
    }

    /// Songs finished most often, over all time (variety beyond the latest weeks).
    func allTime(limit: Int) -> [Track] {
        tracks.values
            .filter { !$0.disliked && $0.finished > 0 }
            .sorted { ($0.finished, $0.score) > ($1.finished, $1.score) }
            .prefix(limit)
            .map { $0 }
    }

    /// An artist as the history knows it: name, channel id, a cover of theirs.
    struct HeardArtist {
        let name: String
        let id: String?
        let cover: String?
    }

    /// Artists heard lately, most recent first (not the ones only skipped).
    func recentArtists(limit: Int) -> [HeardArtist] {
        var seen = Set<String>()
        var out: [HeardArtist] = []
        for tr in tracks.values.sorted(by: { $0.last > $1.last }) where out.count < limit {
            guard !tr.disliked, tr.score > -0.5, let name = tr.artists.first else { continue }
            guard seen.insert(Self.key(name)).inserted else { continue }
            out.append(HeardArtist(name: name, id: tr.artistIds.first, cover: tr.cover))
        }
        return out
    }

    /// Artists listened to longest, all time.
    func topListened(limit: Int) -> [HeardArtist] {
        let ranked = artistSeconds.sorted { $0.value > $1.value }.prefix(limit)
        return ranked.compactMap { key, _ in
            guard let videoId = artistIndex[key]?.best, let best = tracks[videoId],
                  let i = best.artists.firstIndex(where: { Self.key($0) == key }) else { return nil }
            let id = i < best.artistIds.count ? best.artistIds[i] : nil
            return HeardArtist(name: best.artists[i], id: id, cover: best.cover)
        }
    }

    /// Rank off the main actor. Each list has its own limit. Callers decide
    /// how to handle overlaps and artists missing a channel ID.
    nonisolated func rankedArtists(limitPerList: Int) async throws -> [HeardArtist] {
        try Task.checkCancellation()
        let recent = recentArtists(limit: limitPerList)
        try Task.checkCancellation()
        let longest = topListened(limit: limitPerList)
        try Task.checkCancellation()
        return recent + longest
    }

    /// Sets listened to well, to look for similar ones.
    func setSeeds(limit: Int) -> [Track] {
        tracks.values
            .filter { $0.isSet && !$0.disliked && $0.score > 0.5 }
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map { $0 }
    }
}
