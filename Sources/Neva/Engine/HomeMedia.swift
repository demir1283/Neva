import Foundation

@MainActor
enum HomeMedia {
    /// An artist's radio card.
    static func station(_ artist: MediaItem, title: String? = nil, subtitle: String? = nil) -> MediaItem {
        MediaItem(uid: "station-\(artist.recommendationKey)", kind: .artistRadio, title: title ?? artist.title,
                  subtitle: subtitle ?? M.t("\(artist.title) ve benzer sanatçılar", "\(artist.title) and similar artists"), thumbnail: artist.thumbnail,
                  videoId: nil, browseId: artist.browseId, params: nil, playlistId: nil, artists: [],
                  album: nil, duration: nil, explicit: false, play: nil, wide: false, color: nil)
    }

    /// The songs and videos of YouTube Music's history, the last played first, each once, as
    /// cards (whatever device they were played on).
    static func recent(_ history: BrowsePage?, limit: Int = 40) -> [MediaItem] {
        var seen = Set<String>()
        var out: [MediaItem] = []
        for i in (history?.sections ?? []).flatMap(\.items) where out.count < limit {
            guard i.kind == .song || i.kind == .video, let v = i.videoId, seen.insert(v).inserted else { continue }
            let video = i.kind == .video
            out.append(MediaItem(uid: "home-recent-\(v)", kind: i.kind, title: i.title,
                                 subtitle: i.artists.isEmpty ? i.subtitle : i.artists.map(\.name).joined(separator: ", "),
                                 thumbnail: i.thumbnail?.replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w544-h544", options: .regularExpression),
                                 videoId: v, browseId: nil, params: nil, playlistId: nil, artists: i.artists, album: i.album,
                                 duration: i.duration, explicit: i.explicit, play: endpoint(v, nil), wide: video, color: nil))
        }
        return out
    }

    static func item(_ t: ListeningProfile.Track) -> MediaItem {
        let song = t.type == QueueCurator.song
        let artists = zip(t.artists, t.artistIds).map { ArtistRef(name: $0.0, id: $0.1) }
        return MediaItem(uid: "home-again-\(t.videoId)", kind: song ? .song : .video, title: t.title,
                         subtitle: t.artists.joined(separator: ", "),
                         thumbnail: t.cover ?? "https://i.ytimg.com/vi/\(t.videoId)/hqdefault.jpg",
                         videoId: t.videoId, browseId: nil, params: nil, playlistId: nil, artists: artists,
                         album: nil, duration: nil, explicit: false, play: endpoint(t.videoId, nil),
                         wide: !song, color: nil)
    }

    /// The id of `name` among the seed song's artists (YouTube Music's artist channel).
    static func artistId(_ name: String, in seed: ListeningProfile.Track) -> String? {
        let key = ListeningProfile.key(name)
        guard let i = seed.artists.firstIndex(where: { ListeningProfile.key($0) == key }),
              seed.artistIds.indices.contains(i), seed.artistIds[i].hasPrefix("UC") else { return nil }
        return seed.artistIds[i]
    }

    /// A radio started from the artist's best-liked song.
    static func mix(name: String, seed: ListeningProfile.Track) -> MediaItem {
        mix(name: name, videoId: seed.videoId, cover: seed.cover)
    }

    /// A radio around an artist, started from one of their songs.
    static func mix(name: String, videoId: String, cover: String?) -> MediaItem {
        MediaItem(uid: "home-mix-\(videoId)", kind: .mix, title: "\(name) Mix",
                  subtitle: M.t("\(name) ve benzerleri", "\(name) and similar artists"),
                  thumbnail: cover ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg",
                  videoId: nil, browseId: nil, params: nil, playlistId: "RDAMVM" + videoId, artists: [],
                  album: nil, duration: nil, explicit: false, play: endpoint(videoId, "RDAMVM" + videoId),
                  wide: false, color: nil)
    }

    private static func endpoint(_ videoId: String, _ playlistId: String?) -> String {
        var w: [String: String] = ["videoId": videoId]
        if let playlistId { w["playlistId"] = playlistId }
        let data = (try? JSONSerialization.data(withJSONObject: ["watchEndpoint": w])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
