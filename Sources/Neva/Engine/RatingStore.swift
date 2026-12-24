import Foundation
import Observation

@MainActor
protocol RatingStoreDelegate: AnyObject {
    func ratingDidCommit(_ videoId: String, status: LikeStatus)
    /// A nil id means the entire Liked Music index was refreshed.
    func ratingsDidRefresh(videoId: String?)
}

/// Pending choices are visible immediately. Only server acknowledgements
/// update the persistent queue filter and liked index.
@MainActor @Observable
final class RatingStore {
    @ObservationIgnored weak var delegate: (any RatingStoreDelegate)?
    private let source: any CommandSource
    let hidden: HiddenContentStore
    @ObservationIgnored private var accountEpoch = 0

    init(source: any CommandSource, defaults: UserDefaults = .standard,
         hidden: HiddenContentStore? = nil) {
        self.source = source
        self.hidden = hidden ?? HiddenContentStore(defaults: defaults)
    }

    func resetAccount() {
        accountEpoch += 1
        hidden.resetAccount()
        for task in ratingTasks.values { task.cancel() }
        ratingTasks = [:]
        ratingActions = [:]
        pendingRatings = [:]
        likedIndex = nil
        refresh = nil
    }

    @ObservationIgnored var onRatingFailure: (() -> Void)?
    @ObservationIgnored private var ratingTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var ratingActions: [String: () -> Void] = [:]
    private var pendingRatings: [String: LikeStatus] = [:]

    // Serialize writes per song. Only acknowledged choices enter the index.
    func submit(_ id: String, _ status: LikeStatus, track: TrackInfo?, confirmed: (() -> Void)? = nil) {
        ratingActions[id] = confirmed
        let info = track?.videoId == id ? track : nil
        pendingRatings[id] = status
        guard ratingTasks[id] == nil else { return }
        let epoch = accountEpoch
        ratingTasks[id] = Task { [weak self] in
            guard let self else { return }
            while epoch == self.accountEpoch, let choice = self.pendingRatings[id] {
                do {
                    _ = try await self.source.call("rate", ["videoId": id, "status": choice.rawValue], as: Ignored.self)
                    guard epoch == self.accountEpoch else { return }
                    self.updateLiked(id, title: info?.title, artist: info?.artist, status: choice)
                    self.rememberRating(id, choice, track: info)
                    self.delegate?.ratingDidCommit(id, status: choice)
                    if self.pendingRatings[id] == choice { self.ratingActions[id]?() }
                } catch {
                    guard epoch == self.accountEpoch else { return }
                    if self.pendingRatings[id] == choice { self.onRatingFailure?() }
                }
                if self.pendingRatings[id] == choice {
                    self.ratingActions[id] = nil
                    self.pendingRatings[id] = nil
                    self.ratingTasks[id] = nil
                    self.delegate?.ratingsDidRefresh(videoId: id)
                }
            }
        }
    }

    // MARK: - Is the playing song among my liked songs?
    //
    // YouTube's queue data often says nothing about a song being liked (or the song was
    // liked as its music video, under another id), so Liked Music is indexed like the
    // playlists: its video ids and "title|artist" keys, read at launch and kept in step
    // with every rating made here.

    @ObservationIgnored private var likedIndex: IndexedPlaylist?

    /// Replay only acknowledged writes that overlapped the current index read.
    private struct Refresh {
        let id = UUID()
        var changes: [(videoId: String, key: String?, status: LikeStatus)] = []
    }
    @ObservationIgnored private var refresh: Refresh?
    @ObservationIgnored var indexRetryPause: UInt64 = 5_000_000_000

    private func inLiked(_ videoId: String, title: String, artist: String) -> Bool {
        guard let liked = likedIndex else { return false }
        if liked.videos.contains(videoId) { return true }
        if let k = IndexedPlaylist.key(title: title, artist: artist) { return liked.keys.contains(k) }
        return false
    }

    /// A rating YouTube or the user gave wins; otherwise the song is liked when it is in
    /// Liked Music, under this id or as the same song.
    func resolvedLike(_ like: LikeStatus?, _ info: TrackInfo) -> LikeStatus {
        if let pending = pendingRatings[info.videoId] { return pending }
        if disliked.contains(info.videoId) { return .dislike }
        if let like, like == .like || like == .dislike { return like }
        if like == nil || like == .indifferent, inLiked(info.videoId, title: info.title, artist: info.artist) { return .like }
        return .indifferent
    }

    private func updateLiked(_ videoId: String, title: String?, artist: String?, status: LikeStatus) {
        let key = title.flatMap { t in artist.flatMap { IndexedPlaylist.key(title: t, artist: $0) } }
        refresh?.changes.append((videoId, key, status))
        apply(videoId, key: key, status: status)
    }

    private func apply(_ videoId: String, key: String?, status: LikeStatus) {
        if status == .like {
            likedIndex?.videos.insert(videoId)
            if let key { likedIndex?.keys.insert(key) }
        } else {
            likedIndex?.videos.remove(videoId)
            if let key { likedIndex?.keys.remove(key) }
        }
    }

    /// Reads Liked Music's songs (with the playlists' index, LibraryStore.rebuildIndex).
    func refreshLikedIndex() async {
        let request = Refresh()
        refresh = request
        defer { if refresh?.id == request.id { refresh = nil } }
        var best = try? await source.call("playlistIndex", ["playlistId": "LM"], as: PlaylistIndexData.self)
        if best?.isWhole != true {
            // YouTube turned it away, or answered without the songs: once more, a little later.
            guard refresh?.id == request.id, !Task.isCancelled else { return }
            var found = "okunamadı"
            if let best { found = "\(best.tracks.count) şarkı, eksik (\(best.shape ?? "devamı okunamadı"))" }
            EngineLog.write("Beğenilenler dizini: \(found), yeniden denenecek")
            try? await Task.sleep(nanoseconds: indexRetryPause)
            guard refresh?.id == request.id, !Task.isCancelled else { return }
            if let again = try? await source.call("playlistIndex", ["playlistId": "LM"], as: PlaylistIndexData.self),
               again.isWhole || again.tracks.count >= best?.tracks.count ?? 0 { best = again }
        }
        guard let d = best, let current = refresh, current.id == request.id, !Task.isCancelled else { return }
        // Build once, even when many menu actions landed during pagination.
        let changed = Set(current.changes.map { $0.videoId })
        var oldKeys: [String: String] = [:]
        var keys: Set<String> = []
        var videos: Set<String> = []
        for t in d.tracks {
            let key = IndexedPlaylist.key(title: t.t, artist: t.a)
            if changed.contains(t.v) {
                oldKeys[t.v] = key
            } else {
                videos.insert(t.v)
                if let key { keys.insert(key) }
            }
        }
        // Not all of it came: what was known before stays (this launch's own changes are in it).
        if !d.isWhole, let known = likedIndex {
            videos.formUnion(known.videos)
            keys.formUnion(known.keys)
        }
        likedIndex = IndexedPlaylist(id: "LM", title: d.title, thumbnail: nil, editable: false,
                                     videos: videos, keys: keys)
        for change in current.changes {
            apply(change.videoId, key: change.key ?? oldKeys[change.videoId], status: change.status)
        }
        delegate?.ratingsDidRefresh(videoId: nil)
        EngineLog.write("Beğenilenler dizini: \(d.tracks.count) şarkı\(d.isWhole ? "" : ", eksik")")
    }

    // MARK: - Disliked songs stay out of queues

    /// Observed: menus and rows that ask `isDisliked` change with it ("Undo Dislike").
    var disliked: Set<String> { hidden.disliked }

    /// What a list or radio passes over: the disliked songs, those hidden only here ("Fake"),
    /// and the songs of disliked artists (by the artist's id).
    var leftOut: Set<String> { hidden.hiddenKeys.union(disliked) }

    func isDisliked(_ videoId: String?) -> Bool {
        guard let videoId else { return false }
        if let choice = pendingRatings[videoId] { return choice == .dislike }
        return disliked.contains(videoId)
    }

    private func rememberRating(_ videoId: String, _ status: LikeStatus, track: TrackInfo?) {
        PageCache.shared.markStale { $0.hasPrefix("page|VLLM|") }
        hidden.setDisliked(videoId, status == .dislike, track: track)
    }
}
