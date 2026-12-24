import Foundation

@MainActor
enum HomeMixing {
    // MARK: - Mixing

    static func interleave(_ a: [MediaItem], _ b: [MediaItem]) -> [MediaItem] {
        var out: [MediaItem] = []
        for i in 0..<max(a.count, b.count) {
            if i < a.count { out.append(a[i]) }
            if i < b.count { out.append(b[i]) }
        }
        return out
    }

    /// The items in a random order where each one's chance to come early falls with its place
    /// in the list: the first ones are likelier to stay ahead, none is always first. (Each
    /// item draws u in (0, 1] and is ranked by u^(1/w), its weight w = 1 / (place + 2).)
    nonisolated static func weightedShuffle<T>(_ items: [T], using rng: inout some RandomNumberGenerator) -> [T] {
        items.enumerated()
            .map { i, item -> (Double, T) in
                let u = Double.random(in: Double.leastNonzeroMagnitude...1, using: &rng)
                return (pow(u, Double(i + 2)), item)
            }
            .sorted { $0.0 > $1.0 }
            .map(\.1)
    }

    /// Each item once, in order.
    static func unique(_ items: [MediaItem], limit: Int) -> [MediaItem] {
        var keys = Set<String>()
        var out: [MediaItem] = []
        for it in items where out.count < limit {
            if keys.insert(it.recommendationKey).inserted { out.append(it) }
        }
        return out
    }

    /// Each item once, at most `perArtist` per artist.
    private static func varied(_ items: [MediaItem], perArtist: Int, limit: Int) -> [MediaItem] {
        var keys = Set<String>()
        var counts: [String: Int] = [:]
        var out: [MediaItem] = []
        for it in items where out.count < limit {
            guard keys.insert(it.recommendationKey).inserted else { continue }
            let artist = ListeningProfile.key(it.artists.first?.name ?? it.subtitle.components(separatedBy: " • ").first ?? "")
            guard counts[artist, default: 0] < perArtist else { continue }
            counts[artist, default: 0] += 1
            out.append(it)
        }
        return out
    }

    /// A random mix: a share from each source (shuffled), topped up from what's left, then
    /// shuffled again so the sources are spread out.
    static func randomMix(_ sources: [([MediaItem], Int)], perArtist: Int, limit: Int,
                                  using rng: inout some RandomNumberGenerator) -> [MediaItem] {
        var first: [MediaItem] = []
        var rest: [MediaItem] = []
        for (items, share) in sources {
            let shuffled = items.shuffled(using: &rng)
            first += shuffled.prefix(share)
            rest += shuffled.dropFirst(share)
        }
        return varied(first + rest.shuffled(using: &rng), perArtist: perArtist, limit: limit).shuffled(using: &rng)
    }
}
