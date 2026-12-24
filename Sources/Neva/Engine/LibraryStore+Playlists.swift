import Foundation

/// Playlist queries and edits use the same library index and refresh path.
extension LibraryStore {
    /// Playlists a song can be added to: all of mine (from the index), plus any YouTube
    /// offers that the index doesn't know yet. `contains` comes from the index.
    func playlistOptions(for videoId: String, title: String = "", artist: String = "") async throws -> [PlaylistOption] {
        let inside = Set(playlists(containing: videoId, title: title, artist: artist).map(\.id))
        var out = ownPlaylists.map {
            PlaylistOption(playlistId: $0.id, title: $0.title, thumbnail: $0.thumbnail,
                           contains: inside.contains($0.id), privacy: nil)
        }
        let known = Set(out.map(\.playlistId))
        let extra: [PlaylistOption]?
        do {
            extra = try await call("addToPlaylistOptions", ["videoId": videoId], as: [PlaylistOption].self)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            extra = nil
        }
        if let extra {
            if out.isEmpty && extra.isEmpty { throw EngineError.js(M.t("Çalma listesi bulunamadı.", "Playlist not found.")) }
            out.append(contentsOf: extra.filter { !known.contains($0.playlistId) })
        } else if out.isEmpty {
            throw EngineError.js(M.t("Çalma listeleri alınamadı.", "Playlists couldn't be loaded."))
        }
        return out
    }

    func addToPlaylist(_ playlistId: String, videoId: String, track: TrackInfo?) async throws {
        _ = try await call("addToPlaylist", ["playlistId": playlistId, "videoId": videoId], as: Ignored.self)
        let key = track.flatMap { t in t.videoId == videoId ? IndexedPlaylist.key(title: t.title, artist: t.artist) : nil }
        indexAdd(playlistId, videoId: videoId, key: key)
        playlistsChanged(reindex: playlistIndex[playlistId] == nil)
    }

    func removeFromPlaylist(_ playlistId: String, videoId: String, setVideoId: String) async throws {
        _ = try await call("removeFromPlaylist", ["playlistId": playlistId, "videoId": videoId, "setVideoId": setVideoId],
                           as: Ignored.self)
        playlistsChanged()
    }

    func movePlaylistItem(_ playlistId: String, setVideoId: String, before: String?) async throws {
        _ = try await call("movePlaylistItem", ["playlistId": playlistId, "setVideoId": setVideoId,
                                                "beforeSetVideoId": before ?? ""], as: Ignored.self)
        playlistsChanged()
    }

    @discardableResult
    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String] = []) async throws -> String {
        let id: String = try await call("createPlaylist", ["title": title, "description": description,
                                                           "privacy": privacy.rawValue, "videoIds": videoIds])
        playlistsChanged()
        return id
    }

    func updatePlaylist(_ playlistId: String, title: String, description: String, privacy: PlaylistPrivacy) async throws {
        _ = try await call("updatePlaylist", ["playlistId": playlistId, "title": title, "description": description,
                                              "privacy": privacy.rawValue], as: Ignored.self)
        playlistsChanged()
    }

    func deletePlaylist(_ playlistId: String) async throws {
        _ = try await call("deletePlaylist", ["playlistId": playlistId], as: Ignored.self)
        playlistsChanged()
    }

    /// Albums a playlist's page left out (its music videos'), read from its play queue.
    func albumsFor(playlistId: String, videoIds: [String]) async -> [String: AlbumRef] {
        (try? await call("albumsFor", ["playlistId": playlistId, "videoIds": videoIds], as: [String: AlbumRef].self)) ?? [:]
    }

    /// Play counts a playlist's page left out, read from the same list on YouTube.
    /// `albumId`: the album page asking, whose own rows have no count to give.
    func playCounts(playlistId: String, videoIds: [String], albumId: String? = nil) async -> [String: String] {
        (try? await call("playCounts", ["playlistId": playlistId, "videoIds": videoIds, "albumId": albumId ?? ""],
                         as: [String: String].self)) ?? [:]
    }

    /// Lengths a list's page left out (podcast episodes), read from its play queue.
    func lengths(playlistId: String, videoIds: [String]) async -> [String: String] {
        (try? await call("lengths", ["playlistId": playlistId, "videoIds": videoIds], as: [String: String].self)) ?? [:]
    }
}
