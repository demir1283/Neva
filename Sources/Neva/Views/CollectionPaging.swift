import Foundation
import Observation

/// One index for the displayed collection. Playlist entries have distinct
/// identities even when several rows share the same video and metadata.
@Observable final class CollectionTrackIndex {
    private enum Entry: Hashable {
        case playlist(String)
        case row(String)
    }

    @ObservationIgnored private var entries = Set<Entry>()
    @ObservationIgnored private var first: [String: Int] = [:]
    @ObservationIgnored private var repeats: [String: [Int]] = [:]

    // The tracks array publishes the corresponding view update.
    @ObservationIgnored private(set) var columns = TrackColumnSummary()

    // Publish once per batch, never for individual rows or metadata updates.
    private var revision = 0

    func contains(videoId: String) -> Bool {
        _ = revision
        return first[videoId] != nil
    }

    private func key(_ item: MediaItem) -> Entry {
        if let id = item.setVideoId, !id.isEmpty { return .playlist(id) }
        return .row(item.id)
    }

    private func record(_ item: MediaItem, at position: Int) {
        columns.add(item)
        guard let id = item.videoId else { return }
        if first[id] == nil { first[id] = position }
        else { repeats[id, default: []].append(position) }
    }

    /// The initial page and local edits can change every position.
    func rebuild(_ tracks: [MediaItem]) {
        columns = TrackColumnSummary()
        entries.removeAll()
        first.removeAll()
        repeats.removeAll()
        for (i, item) in tracks.enumerated() {
            entries.insert(key(item))
            record(item, at: i)
        }
        revision &+= 1
    }

    func append(_ items: [MediaItem], to tracks: inout [MediaItem]) {
        let previousCount = first.count
        for item in items where item.isTrack && entries.insert(key(item)).inserted {
            record(item, at: tracks.count)
            tracks.append(item)
        }
        if first.count != previousCount { revision &+= 1 }
    }

    /// Resolve positions at response time, including duplicates appended
    /// while the request was in flight.
    func apply<Value>(_ values: [String: Value], to tracks: inout [MediaItem],
                      update: (inout MediaItem, Value) -> Void) {
        func applyAt(_ i: Int, _ value: Value) {
            let previous = tracks[i]
            update(&tracks[i], value)
            columns.replace(previous, with: tracks[i])
        }
        for (id, value) in values {
            guard let i = first[id] else { continue }
            applyAt(i, value)
            if let others = repeats[id] {
                for j in others { applyAt(j, value) }
            }
        }
    }

    static func missing(in rows: ArraySlice<MediaItem>, excluding asked: Set<String>,
                        where needsValue: (MediaItem) -> Bool) -> [String] {
        var seen = Set<String>()
        return rows.compactMap { row in
            guard needsValue(row), let id = row.videoId, !asked.contains(id),
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }
}

/// View-local metadata. Only the resulting rows need to notify SwiftUI.
final class CollectionDetails {
    var foundLengths: [String: String] = [:]
    var foundPlays: [String: String] = [:]
    var foundAlbums: [String: AlbumRef] = [:]
    var askedLengths = Set<String>()
    var askedPlays = Set<String>()
    var askedAlbums = Set<String>()

    func apply(to rows: inout [MediaItem], artists: [ArtistRef]) {
        for i in rows.indices {
            if !artists.isEmpty, rows[i].artists.isEmpty, PlayCount.without(rows[i].subtitle).isEmpty {
                rows[i].artists = artists
            }
            guard let id = rows[i].videoId else { continue }
            if rows[i].album == nil { rows[i].album = foundAlbums[id] }
            if rows[i].plays == nil { rows[i].plays = foundPlays[id] }
            if rows[i].duration?.isEmpty != false, let length = foundLengths[id] { rows[i].duration = length }
        }
    }
}

struct CollectionCursor {
    enum Prompt { case retry, more }
    private(set) var token: String?
    private(set) var prompt: Prompt?
    private var consumed = Set<String>()

    init(_ token: String? = nil) {
        self.token = token
    }

    func request(manual: Bool) -> String? {
        manual || prompt == nil ? token : nil
    }

    mutating func failed() {
        if token != nil { prompt = .retry }
    }

    mutating func advance(to next: String?, added: Int) {
        if let token { consumed.insert(token) }
        token = next.flatMap { $0.isEmpty || consumed.contains($0) ? nil : $0 }
        // No new row can trigger onAppear. Let the user advance once,
        // without automatically following a chain of empty pages.
        prompt = added == 0 && token != nil ? .more : nil
    }
}
