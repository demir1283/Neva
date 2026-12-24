import Foundation

extension BrowseTarget {
    /// What the account played on YouTube Music lately, on any device.
    static let history = BrowseTarget(browseId: "FEmusic_history", params: nil, kind: .browse, title: nil)
}

extension YTMusic {
    /// The account's taste, for the home page, the new releases and the bell: made from
    /// YouTube Music's own history and liked songs.
    /// Both pages come from memory while they are current (PageCache).
    func taste() async -> ListeningProfile {
        let started = ContinuousClock().now
        async let historyPage = try? page(for: .history)
        async let likedPage = try? page(for: .likedSongs)
        let (history, liked) = await (historyPage, likedPage)
        let disliked = ratings.leftOut
        let profile = await Task.detached(priority: .userInitiated) {
            ListeningProfile(history: history, liked: liked, disliked: disliked, now: Date())
        }.value
        EngineLog.write("Zevk profili (YouTube): geçmiş \(history.map { "\($0.sections.flatMap(\.items).count)" } ?? "gelmedi"), "
                        + "beğenilen \(liked.map { "\($0.sections.flatMap(\.items).count)" } ?? "gelmedi"), "
                        + "\(profile.artistScores.count) sanatçı, \(EngineLog.ms(since: started))")
        return profile
    }
}

extension ListeningProfile {
    /// How old each of the history's sections is, about, in days: today, yesterday, this
    /// week, last week, then a month each. (Their titles are in the account's language.)
    private static let sectionDays: [Double] = [0, 1, 4, 10, 25]
    /// YouTube doesn't say how much of a play was heard: all of a song, and of a set as much
    /// as two or three songs, so one set doesn't outweigh an artist's songs.
    private static let mostHeard = 600

    /// From YouTube Music's pages. Each time a song is in the history is one play. A liked
    /// song counts as liked a month ago, and, when it isn't in the history, as played then
    /// (the page is newest first, without dates). `disliked`: songs, and artists, whose
    /// songs don't count at all.
    init(history: BrowsePage?, liked: BrowsePage?, disliked: Set<String>, now: Date) {
        let nowT = now.timeIntervalSince1970
        func play(_ i: MediaItem, _ v: String, at t: Double) -> Play {
            let length = Self.seconds(i.duration)
            let heard = min(max(length, 1), Self.mostHeard)
            return Play(t: Int(t), v: v, ti: i.title, ar: i.artists.map(\.name), ai: i.artists.map(\.id),
                                     ty: i.kind == .song ? QueueCurator.song : nil, len: length, heard: heard, end: "done",
                                     th: i.thumbnail?.replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w544-h544",
                                                                           options: .regularExpression))
        }
        func byDisliked(_ i: MediaItem) -> Bool { i.artists.contains { disliked.contains($0.id) } }
        var plays: [Play] = []
        var heard = Set<String>()
        for (n, section) in (history?.sections ?? []).enumerated() {
            let last = Self.sectionDays.count - 1
            let days = n <= last ? Self.sectionDays[n] : Self.sectionDays[last] + Double(n - last) * 30
            for (k, i) in section.items.enumerated() {
                guard i.kind == .song || i.kind == .video, let v = i.videoId, !byDisliked(i) else { continue }
                plays.append(play(i, v, at: nowT - days * 86_400 - Double(k) * 60))
                heard.insert(v)
            }
        }
        var ratings: [Rating] = []
        for (k, i) in (liked?.sections ?? []).flatMap(\.items).enumerated() {
            guard let v = i.videoId, !byDisliked(i) else { continue }
            let t = nowT - 30 * 86_400 - Double(k) * 3_600
            if heard.insert(v).inserted { plays.append(play(i, v, at: t)) }
            ratings.append(Rating(t: Int(t), v: v, s: "LIKE"))
        }
        ratings += disliked.map { Rating(t: Int(nowT), v: $0, s: "DISLIKE") }
        self.init(plays: plays, ratings: ratings, now: now)
    }

    /// "3:14", "2:14:29" in seconds (0 when it isn't given).
    static func seconds(_ duration: String?) -> Int {
        let parts = (duration ?? "").split(separator: ":").map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return 0 }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }
}
