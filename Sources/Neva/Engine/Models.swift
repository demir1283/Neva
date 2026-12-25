import Foundation

// These types mirror the JSON produced by BridgeScript (Tools/bridge).

/// A word YouTube (or the bridge) writes as a string, with the known ones named. Any other
/// value is kept as it came instead of failing to decode, so a new kind of item from
/// YouTube shows up as an unnamed kind rather than breaking a whole page. In JSON, logs
/// and string interpolation it is the plain string, as before.
protocol StringCode: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
}

extension StringCode {
    var description: String { rawValue }

    // Spelled out so the value is always the bare string in JSON (as the bridge writes it
    // and as saved queues hold it), never a {"rawValue": …} object.
    init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What an item or a page is: a song, an album, an artist…
struct MediaKind: StringCode {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }

    static let song = MediaKind(rawValue: "song")
    static let video = MediaKind(rawValue: "video")
    static let episode = MediaKind(rawValue: "episode")
    static let album = MediaKind(rawValue: "album")
    static let playlist = MediaKind(rawValue: "playlist")
    static let artist = MediaKind(rawValue: "artist")
    static let podcast = MediaKind(rawValue: "podcast")
    static let category = MediaKind(rawValue: "category")
    static let unknown = MediaKind(rawValue: "unknown")
    /// Made by the app: a YouTube Mix page, and an artist's station on the home page.
    static let mix = MediaKind(rawValue: "mix")
    static let artistRadio = MediaKind(rawValue: "artistradio")
    /// Pages only: any other YouTube Music page (explore, charts, a "see all" list).
    static let browse = MediaKind(rawValue: "browse")
}

/// How a row is drawn. The first four come from YouTube Music's pages; the rest are the
/// app's own home page rows.
struct ShelfLayout: StringCode {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }

    static let cards = ShelfLayout(rawValue: "cards")
    static let list = ShelfLayout(rawValue: "list")
    static let nav = ShelfLayout(rawValue: "nav")
    static let top = ShelfLayout(rawValue: "top")
    static let shortcuts = ShelfLayout(rawValue: "shortcuts")
    static let picks = ShelfLayout(rawValue: "picks")
    static let similar = ShelfLayout(rawValue: "similar")
}

/// What a page's header looks like: an album or playlist, an artist, or a plain title.
struct HeaderStyle: StringCode {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }

    static let collection = HeaderStyle(rawValue: "collection")
    static let artist = HeaderStyle(rawValue: "artist")
    static let plain = HeaderStyle(rawValue: "plain")
}

/// A song's rating, in YouTube's words (sent back to it as they are).
struct LikeStatus: StringCode {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }

    static let like = LikeStatus(rawValue: "LIKE")
    static let dislike = LikeStatus(rawValue: "DISLIKE")
    static let indifferent = LikeStatus(rawValue: "INDIFFERENT")
}

/// The player's repeat button: off, the whole queue, or the song playing.
enum RepeatMode: String, Sendable {
    case off = "NONE", all = "ALL", one = "ONE"

    /// The next mode the button goes to.
    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

struct ArtistRef: Codable, Hashable {
    let name: String
    let id: String
}

struct AlbumRef: Codable, Hashable {
    let name: String
    let id: String
}

struct MediaItem: Codable, Identifiable, Hashable {
    let uid: String
    let kind: MediaKind
    let title: String
    var subtitle: String
    var thumbnail: String?
    let videoId: String?
    let browseId: String?
    let params: String?
    let playlistId: String?
    var artists: [ArtistRef]
    var album: AlbumRef?
    var duration: String?
    let explicit: Bool
    let play: String?         // raw YouTube Music endpoint JSON used to start playback
    var wide: Bool
    let color: String?
    /// Entry id inside a playlist (needed to remove or move it).
    var setVideoId: String? = nil
    /// The channel's picture beside the title (home page notifications).
    var avatar: String? = nil
    /// A notification not read yet on YouTube: a dot before the title.
    var unread: Bool? = nil
    /// How often it was played ("4,3 Mn"), for album and playlist pages' Plays column.
    var plays: String? = nil

    var id: String { uid }
    var isTrack: Bool { videoId != nil }
    /// The year in an album's or single's subtitle ("Single • 2024"); nil for songs, whose
    /// subtitle may hold an album named like a year ("1989").
    var releaseYear: String? {
        guard !isTrack else { return nil }
        return subtitle.components(separatedBy: " • ").last { part in
            part.count == 4 && Int(part).map { (1900...2100).contains($0) } == true
        }
    }
    /// The item with the artist's name in front of its subtitle ("Tiësto • Single • 2025"),
    /// for a release taken from the artist's own page, where the name isn't written.
    /// `id`: the artist's page, so the name links to it.
    func by(_ artist: String, id: String? = nil) -> MediaItem {
        guard !artist.isEmpty else { return self }
        var copy = self
        if let id, artists.isEmpty { copy.artists = [ArtistRef(name: artist, id: id)] }
        if !subtitle.localizedCaseInsensitiveContains(artist) {
            copy.subtitle = subtitle.isEmpty ? artist : "\(artist) • \(subtitle)"
        }
        return copy
    }

    /// The same item as a 16:9 card (a video).
    var asWide: MediaItem {
        var copy = self
        copy.wide = true
        return copy
    }
    var isArtist: Bool { kind == .artist }

    var typeLabel: String {
        switch kind {
        case .album: return M.t("Albüm", "Album")
        case .playlist: return M.t("Çalma listesi", "Playlist")
        case .artist: return M.t("Sanatçı", "Artist")
        case .podcast: return "Podcast"
        case .episode: return M.t("Bölüm", "Episode")
        case .video: return "Video"
        case .song: return M.t("Şarkı", "Song")
        case .mix: return "Mix"
        case .artistRadio: return M.t("Radyo", "Radio")
        default: return ""
        }
    }

    var bylineText: String {
        artists.isEmpty ? subtitle : artists.map(\.name).joined(separator: ", ")
    }

    /// Identifies a recommendation across pages ("Bana önerme").
    var recommendationKey: String { videoId ?? playlistId ?? browseId ?? uid }
}

struct MoreLink: Codable, Hashable {
    let browseId: String?
    let params: String?
    let pageType: String?
    let query: String?
}

struct Shelf: Codable, Identifiable {
    let id: String
    let title: String
    let strapline: String?
    let layout: ShelfLayout
    var items: [MediaItem]
    let more: MoreLink?
    var continuation: String?
    let top: MediaItem?
    /// The home page's picks are still being chosen: their place is kept (PicksRow).
    var pending: Bool? = nil

    var hasTracks: Bool { items.contains { $0.isTrack } }
}

struct FilterChip: Codable, Hashable, Identifiable {
    let title: String
    let params: String?
    let browseId: String?
    let selected: Bool
    var id: String { title + (params ?? "") }
}

struct PageHeader: Codable, Equatable {
    let style: HeaderStyle
    let title: String
    let subtitle: String
    let secondSubtitle: String
    let strapline: String
    let description: String
    let thumbnail: String?
    let strapThumb: String?
    let subscribers: String
    let play: String?
    let shuffle: String?
    let radio: String?
    let artists: [ArtistRef]
    /// Set for playlists the account owns.
    var editable: Bool? = nil
    var privacy: String? = nil
    var playlistId: String? = nil
    var rawDescription: String? = nil
    /// Albums and others' playlists: kept in the account's library (nil: the page doesn't say).
    var saved: Bool? = nil
    /// Artist channels: subscription state and what the (un)subscribe calls need.
    var channelId: String? = nil
    var subscribed: Bool? = nil
    var subscriberShort: String? = nil
    var subscribeParams: String? = nil
    var unsubscribeParams: String? = nil
    /// An artist's page without a wide picture: `thumbnail` is their profile picture.
    var portrait: Bool? = nil
}

/// A playlist offered in "Çalma listesine ekle".
struct PlaylistOption: Codable, Identifiable, Hashable {
    let playlistId: String
    let title: String
    var thumbnail: String?
    let contains: Bool
    let privacy: String?
    var raw: String? = nil
    var id: String { playlistId }
}

/// One playlist's songs, as fetched for the membership index.
struct PlaylistIndexData: Codable {
    struct Track: Codable {
        let v: String
        let t: String
        let a: String
    }
    let editable: Bool
    let title: String
    let thumbnail: String?
    let tracks: [Track]
    /// False: some of its pages couldn't be read.
    var complete: Bool? = nil
    /// No songs: the kinds of parts the answer had, for the log.
    var shape: String? = nil

    /// Every song is here, as far as the answer tells. An answer without any may be YouTube
    /// leaving them out, so it doesn't count as "there are none".
    var isWhole: Bool { complete != false && !tracks.isEmpty }
}

/// A library playlist with the ids (and title/artist keys) of its songs.
struct IndexedPlaylist: Codable {
    let id: String
    var title: String
    var thumbnail: String?
    var editable: Bool
    var videos: Set<String>
    /// "title|artist" keys: the same song often exists as a song and as a video.
    var keys: Set<String>

    static func key(title: String, artist: String) -> String? {
        func norm(_ s: String) -> String {
            var out = s.lowercased()
            // Drop "(feat. …)", "[Official Video]" and similar decorations.
            for pattern in [#"\([^)]*\)"#, #"\[[^\]]*\]"#] {
                out = out.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            }
            return String(out.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        }
        let first = artist.replacingOccurrences(of: " ve ", with: ",")
            .components(separatedBy: CharacterSet(charactersIn: ",&")).first ?? artist
        let t = norm(title), a = norm(first)
        guard t.count >= 2, a.count >= 2 else { return nil }
        return t + "|" + a
    }
}

enum PlaylistPrivacy: String, CaseIterable, Identifiable {
    case PRIVATE, UNLISTED, PUBLIC
    var id: String { rawValue }
    var title: String {
        switch self {
        case .PRIVATE: return M.t("Gizli", "Private")
        case .UNLISTED: return M.t("Liste dışı", "Unlisted")
        case .PUBLIC: return M.t("Herkese açık", "Public")
        }
    }
    var icon: String {
        switch self {
        case .PRIVATE: return "lock.fill"
        case .UNLISTED: return "link"
        case .PUBLIC: return "globe"
        }
    }
}

/// Where a page is: what to ask YouTube Music for (browseId + params) and what kind of
/// page it is. Used by the app to navigate and by the engine to load and cache pages.
struct BrowseTarget: Hashable {
    var browseId: String
    var params: String?
    var kind: MediaKind
    var title: String?
    /// Set on an artist's popular songs list: the page gets a made cover with the artist's
    /// name ("<Artist> · Popüler şarkılar") instead of a picture.
    var coverArtist: String? = nil
    /// A mix's page (kind "mix", `params` its play endpoint): its cover and subtitle,
    /// which no YouTube Music page gives.
    var cover: String? = nil
    var about: String? = nil

    static let likedSongs = BrowseTarget(browseId: "VLLM", params: nil, kind: .playlist, title: M.t("Beğenilen Müzikler", "Liked Music"))
}

struct BrowsePage: Codable {
    let header: PageHeader?
    let chips: [FilterChip]
    var sections: [Shelf]
    var continuation: String?
    /// How a page without shelves was read (or what it held instead), for the log.
    var shape: String? = nil
}

struct MoreResult: Codable {
    let items: [MediaItem]
    let continuation: String?
}

struct LibraryData: Codable {
    var playlists: [MediaItem]
    var albums: [MediaItem]
    var artists: [MediaItem]
    var podcasts: [MediaItem] = []

    static let empty = LibraryData(playlists: [], albums: [], artists: [])
    var isEmpty: Bool { playlists.isEmpty && albums.isEmpty && artists.isEmpty && podcasts.isEmpty }

    subscript(list: LibraryFilter) -> [MediaItem] {
        get {
            switch list {
            case .playlists: return playlists
            case .albums: return albums
            case .artists: return artists
            case .podcasts: return podcasts
            }
        }
        set {
            switch list {
            case .playlists: playlists = newValue
            case .albums: albums = newValue
            case .artists: artists = newValue
            case .podcasts: podcasts = newValue
            }
        }
    }
}

/// The first page of one library list.
struct LibraryPage: Codable {
    let items: [MediaItem]
    let continuation: String?
    /// YouTube took the order asked for.
    let ordered: Bool
}

struct LyricsData: Codable {
    let text: String?
    let source: String?
}

struct QueueEntry: Codable, Identifiable, Equatable {
    var index: Int
    var title: String
    let subtitle: String
    let duration: String
    let thumbnail: String?
    var selected: Bool
    let videoId: String?
    /// Set for entries that came from the watch API rather than the page's queue.
    var endpoint: String? = nil
    /// Large cover, artist / album links and rating (native queue only).
    var art: String? = nil
    var artists: [ArtistRef]? = nil
    var album: AlbumRef? = nil
    var like: LikeStatus? = nil
    /// YouTube's kind of upload: MUSIC_VIDEO_TYPE_ATV (song), _OMV (music video), _UGC
    /// (user upload)…
    var videoType: String? = nil
    /// The other half of a song / music video pair, when YouTube Music offers one.
    var alt: [QueueEntry]? = nil
    /// Set on songs the listener put in the queue ("Sıraya Ekle", "Sıradaki Olarak Çal"):
    /// their own identity in lists (the same song may be in the queue twice). A radio's
    /// cleanup never moves them.
    var added: String? = nil
    var id: Int { index }
    /// One identity per occurrence, assigned by QueueStore. Never sent to the service or saved.
    var rowKey: UInt64 = 0

    // Queue membership does not change the underlying recording or saved-session data.
    static func == (a: Self, b: Self) -> Bool {
        a.index == b.index && a.title == b.title && a.subtitle == b.subtitle
            && a.duration == b.duration && a.thumbnail == b.thumbnail && a.selected == b.selected
            && a.videoId == b.videoId && a.endpoint == b.endpoint && a.art == b.art
            && a.artists == b.artists && a.album == b.album && a.like == b.like
            && a.videoType == b.videoType && a.alt == b.alt && a.added == b.added
    }

    private enum CodingKeys: String, CodingKey {
        case index, title, subtitle, duration, thumbnail, selected, videoId, endpoint, art
        case artists, album, like, videoType, alt, added
    }

    /// "3:45" / "1:02:03" → seconds.
    var seconds: Double {
        duration.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }
}

/// A playback queue built by the app itself (no web player involved).
struct WatchQueue: Codable {
    let items: [QueueEntry]
    let current: Int
    let continuation: String?
    /// A radio or mix YouTube Music builds on its own (the app may arrange it).
    var radio: Bool? = nil
}

/// Videos and mixes from regular YouTube (home feed or "up next").
struct YouTubeFeed: Decodable {
    let items: [YouTubeVideo]
    /// Filtered to music by YouTube itself.
    let musicOnly: Bool
    /// When nothing came: the answer's shape (keys only, no content), for the diagnostic log.
    var summary: String? = nil
    /// The next page of a search.
    var continuation: String? = nil
}

struct YouTubeVideo: Decodable {
    let item: MediaItem
    let channel: String
    let channelId: String?
    let seconds: Double
    let mix: Bool
    /// How long ago it was uploaded, in days (when YouTube shows it).
    let ageDays: Double?
    /// The channel's picture (when YouTube sends it).
    let avatar: String?
}

/// One entry of YouTube's notifications (the bell), see ytNotifications in Tools/bridge.
struct YouTubeNotification: Decodable {
    /// video (upload, premiere, live stream), short, comment, post, other.
    let kind: String
    let videoId: String?
    let title: String
    /// What comes before the title: "Tomorrowland yükledi".
    let lead: String
    let ageDays: Double?
    let ageText: String
    let read: Bool
    let thumbnail: String?
    let avatar: String?
}

struct NotificationFeed: Decodable {
    let items: [YouTubeNotification]
    /// Counts and field names only, for the diagnostic log.
    let summary: String
}

/// A video's channel and YouTube category (see ytVideoInfo in Tools/bridge).
struct YouTubeVideoInfo: Decodable {
    let channelId: String?
    let channel: String
    let category: String?
    let seconds: Double
}

/// A listening report started with YouTube (see trackStart in Tools/bridge).
struct ListenTicket: Decodable {
    let session: String?
}

/// YouTube Music's playlist ids. "RD…" are the mixes and radios it builds as you play,
/// except "RDCLAK…": its editorial playlists ("Presenting …", "Sertifikalı Pop"), pages
/// like any other that can be kept in the library.
enum PlaylistID {
    static func plain(_ id: String) -> String { id.hasPrefix("VL") ? String(id.dropFirst(2)) : id }
    static func isEditorial(_ id: String) -> Bool { plain(id).hasPrefix("RDCLAK") }
    static func isMix(_ id: String) -> Bool { plain(id).hasPrefix("RD") && !isEditorial(id) }
}

struct BootInfo: Codable {
    let loggedIn: Bool
    let visitorData: String?
    let parsed: Bool
    let playerJs: String?
    let sts: Int?
    /// The page names a channel (brand) account to act as (absent in older scripts).
    var channelAccount: Bool? = nil
}

/// Audio streams of one video, as YouTube Music's web player receives them.
/// As-you-type suggestions for the search field.
struct SearchSuggestions: Codable {
    struct Suggestion: Codable, Hashable {
        let text: String
        /// "history" (your recent searches), "music" (YouTube Music) or "youtube".
        let source: String
    }
    let suggestions: [Suggestion]
    /// Artists, songs, albums… YouTube Music offers for the text, with covers.
    let items: [MediaItem]
}

struct PlayerData: Codable {
    struct Format: Codable {
        let itag: Int
        let mimeType: String
        let bitrate: Int
        let averageBitrate: Int
        let url: String?
        let cipher: String?
        let approxDurationMs: String?
        /// Byte ranges [start, end] of the file's header and of its index.
        let initRange: [Int]?
        let indexRange: [Int]?
        let drc: Bool
        let isDefault: Bool
        let loudnessDb: Double?
    }
    let status: String
    let reason: String
    let videoId: String?
    let length: Double
    let formats: [Format]
    let hls: String?
    let sabr: Bool
    let loudnessDb: Double?
    /// Which of regular YouTube's players answered (ytPlayerData), for the log.
    var client: String? = nil
}

struct BylineLink: Codable, Hashable {
    let text: String
    let kind: MediaKind       // artist, album
    let id: String
}

/// The part of the player state that only changes when the track changes.
struct TrackInfo: Equatable {
    let videoId: String
    let title: String
    let artist: String
    let album: String
    let artwork: String?
    let duration: Double
    let links: [BylineLink]

    var artistLinks: [ArtistRef] {
        links.filter { $0.kind == .artist }.map { ArtistRef(name: $0.text, id: $0.id) }
    }
    var albumLink: BylineLink? { links.first { $0.kind == .album } }
}

struct TrackMeta: Codable, Equatable {
    let artists: [ArtistRef]
    let album: AlbumRef?
}

/// A track's links together with the track they belong to (YTMusic.trackMeta).
struct TrackMetaState: Equatable {
    let videoId: String
    let meta: TrackMeta?
}

struct AccountInfo: Codable, Equatable {
    let name: String
    let handle: String
    let photo: String?
}
