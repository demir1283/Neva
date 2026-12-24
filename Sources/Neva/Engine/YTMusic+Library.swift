import Foundation

/// Keep the view-facing API stable. LibraryStore owns the index and publishes edits.
extension YTMusic {
    var library: LibraryData { libraryStore.library }
    var libraryLoading: Bool { libraryStore.loading }
    func libraryItems(_ list: LibraryFilter) -> [MediaItem] { libraryStore.items(in: list) }
    func libraryPaging(_ list: LibraryFilter) -> Bool { libraryStore.isPaging(list) }
    func librarySort(_ list: LibraryFilter) -> LibrarySort { libraryStore.order(for: list) }
    var playlistRevision: Int { libraryStore.playlistRevision }

    /// Every library list: waits for the first pages; the rest come in behind them.
    func loadLibrary() async {
        await libraryStore.loadAll()
    }

    /// Shows `list` in `sort` (LibraryStore).
    func sortLibrary(_ list: LibraryFilter, _ sort: LibrarySort) {
        libraryStore.sort(list, sort)
    }

    // MARK: - Keeping things in the library (LibraryStore)

    func inLibrary(_ item: MediaItem) -> Bool { libraryStore.contains(item) }

    /// Whether the menu can add the item to the library or take it out (LibraryStore).
    func canKeepInLibrary(_ item: MediaItem) -> Bool { libraryStore.canKeep(item) }

    /// Adds the item to the library or takes it out (an artist: subscribe / unsubscribe).
    @discardableResult
    func setInLibrary(_ item: MediaItem, _ on: Bool) async -> Bool { await libraryStore.set(item, on) }

    func setSubscribed(_ on: Bool, channelId: String, params: String?) async throws {
        try await libraryStore.setSubscribed(on, channelId: channelId, params: params)
    }

    // MARK: - Playlists

    /// Titles of my playlists that contain the current song (player bar indicator).
    var savedIn: [String] {
        guard let t = track else { return [] }
        return libraryStore.playlists(containing: t.videoId, title: t.title, artist: t.artist).map(\.title)
    }

    func playlistOptions(for videoId: String, title: String = "", artist: String = "") async throws -> [PlaylistOption] {
        try await libraryStore.playlistOptions(for: videoId, title: title, artist: artist)
    }

    func addToPlaylist(_ playlistId: String, videoId: String) async throws {
        try await libraryStore.addToPlaylist(playlistId, videoId: videoId, track: track)
    }

    func removeFromPlaylist(_ playlistId: String, videoId: String, setVideoId: String) async throws {
        try await libraryStore.removeFromPlaylist(playlistId, videoId: videoId, setVideoId: setVideoId)
    }

    func movePlaylistItem(_ playlistId: String, setVideoId: String, before: String?) async throws {
        try await libraryStore.movePlaylistItem(playlistId, setVideoId: setVideoId, before: before)
    }

    @discardableResult
    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String] = []) async throws -> String {
        try await libraryStore.createPlaylist(title: title, description: description, privacy: privacy, videoIds: videoIds)
    }

    func updatePlaylist(_ playlistId: String, title: String, description: String, privacy: PlaylistPrivacy) async throws {
        try await libraryStore.updatePlaylist(playlistId, title: title, description: description, privacy: privacy)
    }

    func deletePlaylist(_ playlistId: String) async throws {
        try await libraryStore.deletePlaylist(playlistId)
    }

    func albumsFor(playlistId: String, videoIds: [String]) async -> [String: AlbumRef] {
        await libraryStore.albumsFor(playlistId: playlistId, videoIds: videoIds)
    }

    func playCounts(playlistId: String, videoIds: [String], albumId: String? = nil) async -> [String: String] {
        await libraryStore.playCounts(playlistId: playlistId, videoIds: videoIds, albumId: albumId)
    }

    func lengths(playlistId: String, videoIds: [String]) async -> [String: String] {
        await libraryStore.lengths(playlistId: playlistId, videoIds: videoIds)
    }
}
