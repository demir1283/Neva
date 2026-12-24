import Foundation

@MainActor
enum HomeNotifications {
    static let notificationDays = 14

    /// "Senin için bildirimler": the regular uploads (not Shorts, Mixes or clips under a
    /// minute) of the last two weeks from the music channels you follow, newest first, from
    /// YouTube's subscriptions feed. The bell itself carries almost only Shorts, so it only
    /// marks the uploads it announced and you haven't read.
    ///
    /// Also the bell's list at the top right (Inbox).
    ///
    /// A channel counts as music when you follow it as an artist on YouTube Music, when you
    /// listened to it on YouTube Music, or when its video is in YouTube's Music category (looked
    /// up once per channel, newest uploads first, and kept a week: MusicChannels).
    static func notificationItems(_ engine: YTMusic, _ notes: [YouTubeNotification], uploads: [YouTubeVideo],
                                  artistIds: Set<String>, heardIds: Set<String>) async -> [MediaItem] {
        var seen = Set<String>()
        let recent = uploads.filter { u in
            guard !u.mix, u.seconds >= 60, let age = u.ageDays, age <= Double(notificationDays),
                  u.channelId != nil, let v = u.item.videoId else { return false }
            return seen.insert(v).inserted
        }
        guard !recent.isEmpty else {
            EngineLog.write("Bildirimler: abonelik akışında (\(uploads.count) video) son \(notificationDays) günden normal yükleme yok")
            return []
        }

        // One video of each channel not decided yet.
        func decided(_ channel: String) -> Bool {
            artistIds.contains(channel) || heardIds.contains(channel) || engine.musicChannels[channel] != nil
        }
        var channelOfLookup: [String: String] = [:]
        for u in recent {
            guard let c = u.channelId, let v = u.item.videoId, !decided(c),
                  !channelOfLookup.values.contains(c) else { continue }
            channelOfLookup[v] = c
        }
        let lookups = Array(channelOfLookup.keys.sorted { a, b in
            (recent.firstIndex { $0.item.videoId == a } ?? 0) < (recent.firstIndex { $0.item.videoId == b } ?? 0)
        }.prefix(40))
        let session = engine.sessionID
        let infos = await videoInfos(engine, lookups)
        guard !Task.isCancelled, engine.sessionID == session else { return [] }
        var answered = 0
        for (v, info) in infos {
            guard let c = channelOfLookup[v], let category = info.category else { continue }
            answered += 1
            if engine.musicChannels[c] == nil {
                engine.musicChannels[c] = YTWords.is(category, .music)
            }
        }
        if answered > 0 { engine.musicChannels.save() }

        let unread = Set(notes.filter { !$0.read }.compactMap(\.videoId))
        var notMusic = 0
        let items = recent.compactMap { u -> MediaItem? in
            guard let c = u.channelId, let v = u.item.videoId else { return nil }
            guard artistIds.contains(c) || heardIds.contains(c) || engine.musicChannels[c] == true else {
                notMusic += 1
                return nil
            }
            var item = MediaItem(uid: "note-\(v)", kind: .video, title: u.item.title,
                                 subtitle: [u.channel, Self.uploadAge(u.ageDays)].filter { !$0.isEmpty }.joined(separator: " • "),
                                 thumbnail: u.item.thumbnail, videoId: v, browseId: nil, params: nil, playlistId: nil,
                                 artists: u.item.artists.isEmpty ? [ArtistRef(name: u.channel, id: c)] : u.item.artists,
                                 album: nil, duration: u.item.duration,
                                 explicit: false, play: u.item.play, wide: true, color: nil)
            item.avatar = u.avatar
            item.unread = unread.contains(v) ? true : nil
            return item
        }
        EngineLog.write("Bildirimler: \(recent.count) yükleme (son \(notificationDays) gün), \(lookups.count) kanal sorgusu "
                        + "(\(answered) yanıt), müzik olmayan \(notMusic), rafta \(items.count); "
                        + "\(artistIds.count) sanatçı, \(heardIds.count) dinlenen kanal")
        return items
    }

    /// "Senin için bildirimler": the bell's list as it is (newest first: uploads of the music
    /// channels you follow, new releases of the artists you follow), a video as itself and a
    /// release as its songs, three at most (a single: its song). A release's first song takes
    /// its place; the others come further on, among what came after it, so one release
    /// doesn't fill the row. Album pages come from memory when opened lately.
    static func notificationRow(_ engine: any HomePageSource, _ bell: [MediaItem]) async -> [MediaItem] {
        let releases = bell.filter { $0.kind == .album && $0.browseId != nil }.prefix(12)
        var songsOf: [String: [MediaItem]] = [:]
        await withTaskGroup(of: (String, [MediaItem]).self) { group in
            for r in releases {
                guard let id = r.browseId else { continue }
                group.addTask { @MainActor in
                    let target = BrowseTarget(browseId: id, params: nil, kind: .album, title: r.title)
                    let page = try? await engine.page(for: target, force: false)
                    let songs = (page?.sections.flatMap(\.items) ?? []).filter(\.isTrack).prefix(3).map { t -> MediaItem in
                        var song = t
                        if song.thumbnail == nil { song.thumbnail = r.thumbnail }
                        if song.album == nil { song.album = AlbumRef(name: r.title, id: id) }
                        if song.artists.isEmpty { song.artists = r.artists }
                        song.subtitle = r.subtitle
                        song.avatar = r.avatar
                        song.unread = r.unread
                        return song
                    }
                    return (id, Array(songs))
                }
            }
            for await (id, songs) in group where !songs.isEmpty { songsOf[id] = songs }
        }
        let groups = bell.map { item -> [MediaItem] in
            guard item.kind == .album, let id = item.browseId, let songs = songsOf[id] else { return [item] }
            return songs
        }
        let row = sprinkle(groups)
        EngineLog.write("Senin için bildirimler: \(bell.count) bildirim, \(songsOf.count) yeni çıkış şarkılarıyla, \(row.count) kart")
        return row
    }

    /// The groups in order, each one's first item in its place and the rest held back: each
    /// of them three places after the one before it (two other items in between), or at the
    /// end when the row runs out first.
    nonisolated static func sprinkle<T>(_ groups: [[T]]) -> [T] {
        var out: [T] = []
        var held: [(at: Int, item: T)] = []
        func letOut() {
            while let i = held.indices.filter({ held[$0].at <= out.count }).min(by: { held[$0].at < held[$1].at }) {
                out.append(held.remove(at: i).item)
            }
        }
        for group in groups {
            letOut()
            guard let first = group.first else { continue }
            let place = out.count
            out.append(first)
            for (k, item) in group.dropFirst().enumerated() { held.append((place + 3 * (k + 1), item)) }
        }
        out.append(contentsOf: held.sorted { $0.at < $1.at }.map(\.item))
        return out
    }

    /// "Bugün", "Dün", "3 gün önce".
    private static func uploadAge(_ days: Double?) -> String {
        guard let days else { return "" }
        switch Int(days) {
        case ..<1: return M.t("Bugün", "Today")
        case 1: return M.t("Dün", "Yesterday")
        case let n: return M.t("\(n) gün önce", "\(n) days ago")
        }
    }

    private static func videoInfos(_ engine: YTMusic, _ ids: [String]) async -> [String: YouTubeVideoInfo] {
        await withTaskGroup(of: (String, YouTubeVideoInfo?).self) { group in
            for id in ids { group.addTask { (id, await engine.youtubeVideoInfo(id)) } }
            var out: [String: YouTubeVideoInfo] = [:]
            for await (id, info) in group { if let info { out[id] = info } }
            return out
        }
    }

    static func loadNotifications(_ engine: YTMusic) async -> NotificationFeed? {
        do {
            return try await engine.youtubeNotifications(days: notificationDays)
        } catch {
            EngineLog.write("Bildirimler alınamadı: \(error.localizedDescription)")
            return nil
        }
    }
}
