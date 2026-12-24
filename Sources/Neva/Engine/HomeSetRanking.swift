import Foundation

@MainActor
enum HomeSetRanking {
    /// Kinds of music, most specific first (normalised, as in titles).
    nonisolated private static let genreWords = [
        "melodic techno", "melodic house", "afro house", "organic house", "deep house", "tech house",
        "progressive house", "indie dance", "minimal techno", "hard techno", "peak time techno",
        "nu disco", "drum and bass", "psytrance", "lo fi", "lofi", "downtempo", "chillout", "chill house",
        "techno", "house", "trance", "dubstep", "ambient", "jazz", "soul", "funk", "disco", "hip hop",
        "rap", "trap", "turkce pop", "arabesk", "pop", "rock", "metal", "edm", "chill",
    ]

    // Keep the original phrase order so "deep house" wins over "house".
    nonisolated private static let genresByFirstWord = Dictionary(grouping: genreWords.indices) {
        genreWords[$0].prefix { $0 != " " }
    }

    /// The kinds of music you listen to most, from the titles of your playlists and of what
    /// you played (sets count most: their titles usually name the genre).
    nonisolated static func scanGenres(_ profile: ListeningProfile, titles: [String]) async throws -> [String] {
        try Task.checkCancellation()
        let result = topGenres(profile, playlists: titles, limit: 3)
        try Task.checkCancellation()
        return result
    }

    nonisolated static func topGenres(_ profile: ListeningProfile, playlists: [String], limit: Int) -> [String] {
        var counts: [String: Double] = [:]
        func count(_ text: String, _ weight: Double) {
            let normalized = QueueCurator.normalize(text)
            var candidates = Set<Int>()
            for word in normalized.split(separator: " ") {
                if let matches = genresByFirstWord[word] { candidates.formUnion(matches) }
            }
            guard !candidates.isEmpty else { return }
            var hay = " " + normalized + " "
            for index in candidates.sorted() {
                let g = genreWords[index]
                guard hay.contains(" \(g) ") else { continue }
                counts[g, default: 0] += weight
                hay = hay.replacingOccurrences(of: " \(g) ", with: " ")
            }
        }
        for title in playlists {
            if Task.isCancelled { return [] }
            count(title, 2)
        }
        for t in profile.tracks.values where !t.disliked && t.score > 0 {
            if Task.isCancelled { return [] }
            count(t.title, t.isSet ? 3 : 1)
        }
        return counts.filter { $0.value >= 1 }.sorted { $0.value > $1.value }.prefix(limit).map { $0.key }
    }

    /// Artist names (normalised) from your history, the artists you follow and your picks.
    static func listenedNames(_ artists: [ListeningProfile.HeardArtist], _ followed: [MediaItem], _ songs: [MediaItem]) -> Set<String> {
        var names = Set(artists.map { QueueCurator.normalize($0.name) })
        names.formUnion(followed.map { QueueCurator.normalize($0.title) })
        for s in songs { names.formUnion(s.artists.map { QueueCurator.normalize($0.name) }) }
        return names.filter { $0.count >= 3 }
    }

    /// Whether a YouTube video names one of these artists in its title or channel.
    static func mentions(_ v: YouTubeVideo, _ names: Set<String>) -> Bool {
        let hay = " " + QueueCurator.normalize(v.item.title + " " + v.channel) + " "
        return names.contains { hay.contains(" \($0) ") }
    }

    /// YouTube's order, nudged by how much the history likes each channel or artist.
    static func rank(_ list: [YouTubeVideo], _ profile: ListeningProfile) -> [YouTubeVideo] {
        let n = Double(max(list.count, 1))
        return list.enumerated()
            .map { (i, v) -> (YouTubeVideo, Double) in
                (v, (n - Double(i)) / n + 0.5 * min(2, max(-2, profile.affinity(v.channel))))
            }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }
}
