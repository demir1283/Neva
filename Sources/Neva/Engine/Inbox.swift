import Foundation
import Observation

/// The bell at the top right: the latest music from the channels and artists you follow,
/// newest first: an upload by when it went up, a release by the day it came out (its first
/// song's publish date, looked up once and kept), or else by when the bell first listed it.
///
/// - From YouTube: the regular uploads of the last two weeks from the music channels you
///   follow (the home page's "Senin için bildirimler", HomeNotifications.notificationItems): no
///   Shorts, comments or posts, no channels that aren't music.
/// - From YouTube Music: the new singles and albums of artists you follow that YouTube
///   Music lists as new releases (here and worldwide), first; many come out there without
///   an upload on the artist's YouTube channel. And when an upload is a new release of an
///   artist you follow (NewReleases.followed), it shows as that release instead of the video.
///
/// What you have seen is kept on this Mac only (nothing is marked read on YouTube): the bell
/// shows a dot while something new is waiting, and the panel marks it until it is closed.
/// Refreshed shortly after launch, then every 30 minutes, and on opening when older than
/// 5 minutes.
@MainActor
@Observable
final class Inbox {
    static let shared = Inbox()

    private(set) var items: [MediaItem] = []
    private(set) var loading = false
    private(set) var loadedAt: Date?
    /// Items in the list not seen yet (the bell's dot).
    private(set) var unseen = 0

    private var preferences = InboxPreferences(.pending)
    private var seen: Set<String> = []
    /// The list being made, if any, and the session it is for: whoever asks meanwhile (the
    /// bell, the home page) waits for it instead of making another. The task itself stores
    /// the list it made, so a waiter finds it in place as soon as the task is done.
    @ObservationIgnored private var building: (session: Int, task: Task<Void, Never>)?
    /// The engine session (YTMusic.sessionID) the list was made for: a list made before the
    /// account changed or reconnected is never handed out as this account's.
    @ObservationIgnored private var builtFor = -1
    private static let interval: UInt64 = 30 * 60 * 1_000_000_000
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// What the user said not to recommend, asked for each time a list is made. Given by
    /// the app at `start`, so the engine doesn't reach up into the app layer for it.
    @ObservationIgnored private var hiddenKeys: @MainActor () -> Set<String> = { [] }

    private init() {}

    func activate(_ scope: AccountScope) {
        guard preferences.scope != scope else { return }
        reset()
        preferences = InboxPreferences(scope)
        seen = preferences.seen
    }

    func start(hidden: @escaping @MainActor () -> Set<String>) {
        hiddenKeys = hidden
        guard loop == nil else { return }
        loop = Task { [weak self] in
            // After the home page has had its turn.
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            while !Task.isCancelled {
                // The home page may have just made it.
                _ = await self?.latest()
                try? await Task.sleep(nanoseconds: Self.interval)
            }
        }
    }

    /// Made for this session, five minutes ago at most; an empty list (YouTube didn't answer,
    /// say) only for a minute, so the next look tries again.
    private func isFresh(for session: Int) -> Bool {
        guard builtFor == session, let at = loadedAt else { return false }
        return Date().timeIntervalSince(at) < (items.isEmpty ? 60 : 5 * 60)
    }

    func reset() {
        building?.task.cancel()
        building = nil
        loading = false
        items = []
        unseen = 0
        loadedAt = nil
        builtFor = -1
    }

    func refreshIfStale() {
        if isFresh(for: YTMusic.shared.sessionID) { return }
        Task { await refresh() }
    }

    /// The list, newest first: the one made in the last five minutes for this session, or a
    /// new one. The home page's "Senin için bildirimler" is made from it too.
    func latest() async -> [MediaItem] {
        if isFresh(for: YTMusic.shared.sessionID) { return items }
        let session = YTMusic.shared.sessionID
        await refresh()
        return builtFor == session && session == YTMusic.shared.sessionID ? items : []
    }

    func refresh() async {
        let engine = YTMusic.shared
        guard engine.loggedIn else { return }
        let session = engine.sessionID
        // Whoever asks while a list is being made waits for it, once. (Waiting again and
        // again on the same task spun the main thread forever: a finished task answers at
        // once, without letting its maker store the list.)
        if let running = building {
            await running.task.value
            if running.session == session { return }
        }
        // Made for an earlier session: a new one, unless another caller started it meanwhile.
        if let running = building, running.session == session {
            await running.task.value
            return
        }
        guard engine.sessionID == session, engine.loggedIn else { return }
        loading = true
        let hidden = hiddenKeys()
        let preferences = self.preferences
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let list = await Self.build(engine, hidden: hidden, preferences: preferences)
            guard let self, !Task.isCancelled else { return }
            defer {
                if self.building?.session == session {
                    self.building = nil
                    self.loading = false
                }
            }
            guard engine.sessionID == session, engine.loggedIn, self.preferences === preferences else { return }
            self.items = list
            self.loadedAt = Date()
            self.builtFor = session
            self.unseen = list.filter { !self.seen.contains($0.uid) }.count
            EngineLog.write("Bildirim zili: \(list.count) öğe, \(self.unseen) yeni")
        }
        building = (session, task)
        await task.value
    }

    func isNew(_ item: MediaItem) -> Bool { !seen.contains(item.uid) }

    /// The panel was closed: what it showed counts as seen.
    func markSeen() {
        guard !items.isEmpty else { return }
        preferences.markSeen(items.map(\.uid))
        seen = preferences.seen
        unseen = 0
    }

    /// The uploads of the music channels you follow, newest first: ready long before the
    /// whole list (whose releases need their artists' pages). The home page's showcase asks
    /// for them at the same moment; the two share one reading.
    static func videos(_ engine: YTMusic, profile: ListeningProfile) async -> [MediaItem] {
        (try? await videoReads.value(for: engine.accountEpoch) {
            async let subsTask = try? engine.subscribedArtists()
            async let uploadsTask = try? engine.youtubeSubscriptions()
            async let notesTask = HomeNotifications.loadNotifications(engine)
            let heard = try await profile.rankedArtists(limitPerList: 300)
            let subs = await subsTask ?? []
            let uploads = (await uploadsTask)?.items ?? []
            let notes = await notesTask
            try Task.checkCancellation()
            if let notes { EngineLog.write("Bildirimler: \(notes.summary)") }
            return await HomeNotifications.notificationItems(engine, notes?.items ?? [], uploads: uploads,
                                                             artistIds: Set(subs.compactMap(\.browseId)),
                                                             heardIds: Set(heard.compactMap(\.id)))
        }) ?? []
    }

    private static let videoReads = SharedReads<Int, [MediaItem]>()

    private static func build(_ engine: YTMusic, hidden: Set<String>, preferences: InboxPreferences) async -> [MediaItem] {
        let account = engine.accountTask
        let epoch = engine.accountEpoch
        async let profileTask = engine.taste()
        async let subsTask = try? engine.subscribedArtists()
        async let uploadsTask = try? engine.youtubeSubscriptions()
        async let localNewTask = try? engine.browse("FEmusic_new_releases", params: nil)
        async let worldNewTask = try? engine.browse("FEmusic_new_releases", params: nil, region: "US")
        let profile = await profileTask
        guard epoch == engine.accountEpoch else { return [] }
        let subs = await subsTask ?? []
        let uploads = (await uploadsTask)?.items ?? []
        guard epoch == engine.accountEpoch else { return [] }

        func wanted(_ i: MediaItem) -> Bool {
            !hidden.hides(i) && !profile.isUnwanted(i.videoId)
        }
        let videos = await Self.videos(engine, profile: profile).filter(wanted)
        guard account.isCurrent, epoch == engine.accountEpoch else { return [] }
        let releases = await NewReleases.followed(engine, epoch: epoch, subs: subs, uploads: uploads, profile: profile, wanted: wanted)

        // YouTube Music's new releases by the artists you follow.
        let followedIds = Set(subs.compactMap(\.browseId))
        let followedKeys = Set(subs.map { ListeningProfile.key($0.title) })
        let newPages = [await localNewTask, await worldNewTask].compactMap { $0 }
        var newReleases: [MediaItem] = []
        for item in newPages.flatMap({ $0.sections.flatMap(\.items) }) where item.kind == .album && wanted(item) {
            let byFollowed = item.artists.contains { followedIds.contains($0.id) || followedKeys.contains(ListeningProfile.key($0.name)) }
            guard byFollowed, !newReleases.contains(where: { $0.recommendationKey == item.recommendationKey }) else { continue }
            var r = item
            r.subtitle = [r.subtitle, M.t("YouTube Music'te yeni", "New on YouTube Music")].joined(separator: " • ")
            newReleases.append(r)
        }

        var ages: [String: Double] = [:]
        for u in uploads { if let v = u.item.videoId, let a = u.ageDays, ages[v] == nil { ages[v] = a } }
        let now = Date()
        var dates: [String: Date] = [:]

        var used = Set<String>()
        let fromUploads = videos.prefix(40).compactMap { v -> MediaItem? in
            var item = v
            let uploaded = v.videoId.flatMap { ages[$0] }.map { now.addingTimeInterval(-$0 * 86_400) }
            if let channel = v.artists.first?.id,
               let release = releases.first(where: { r in
                   r.artists.contains { $0.id == channel } && HomeContentRules.sameTitle(r.title, v.title)
               }) {
                // The single or album on YouTube Music, dated by its upload.
                item = release
                item.subtitle = [Self.kind(of: release), v.subtitle].filter { !$0.isEmpty }.joined(separator: " • ")
                item.avatar = v.avatar
                item.unread = v.unread
                item.wide = false
            }
            guard used.insert(item.uid).inserted else { return nil }
            if let uploaded { dates[item.uid] = uploaded }
            return item
        }
        // A release already shown for its upload isn't listed twice.
        let shown = Set(fromUploads.map(\.recommendationKey))
        let releasesOnly = newReleases.filter { r in
            !shown.contains(r.recommendationKey)
                && !fromUploads.contains { HomeContentRules.sameTitle(r.title, $0.title) && $0.artists.first?.id == r.artists.first?.id }
        }
        guard !Task.isCancelled, epoch == engine.accountEpoch else { return [] }
        let released = await releaseDays(engine, releasesOnly, preferences: preferences)
        guard !Task.isCancelled, epoch == engine.accountEpoch else { return [] }
        for r in releasesOnly { dates[r.uid] = released[r.recommendationKey] }
        EngineLog.write("Bildirim zili: YouTube Music'te yeni \(releasesOnly.count) (\(released.count) tarihli), yükleme \(fromUploads.count)")
        // Releases put under a followed artist's name by someone else stay out (ReleaseCheck).
        return await ReleaseCheck.shared.keepOwn(Self.newestFirst(releasesOnly + fromUploads, dates: dates))
    }

    /// Newest first; what has no date keeps its place among the undated, after the dated.
    nonisolated static func newestFirst(_ items: [MediaItem], dates: [String: Date]) -> [MediaItem] {
        items.enumerated().sorted { a, b in
            switch (dates[a.element.uid], dates[b.element.uid]) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    private static let releaseDatesKey = "inboxReleaseDates"
    private static let firstListedKey = "inboxFirstListed"

    /// The day each release came out, looked up once and kept on this Mac. A release whose
    /// day YouTube doesn't give is dated by when the bell first listed it.
    private static func releaseDays(_ engine: YTMusic, _ releases: [MediaItem],
                                    preferences: InboxPreferences) async -> [String: Date] {
        let session = engine.sessionID
        var known = preferences.dates(releaseDatesKey)
        var listed = preferences.dates(firstListedKey)
        let missing = releases.filter { known[$0.recommendationKey] == nil && $0.browseId?.hasPrefix("MPRE") == true }
        let found = await withTaskGroup(of: (String, Date?).self) { group in
            for r in missing.prefix(20) {
                let key = r.recommendationKey, id = r.browseId ?? ""
                group.addTask { (key, await engine.releaseDate(id)) }
            }
            var out: [String: Date] = [:]
            for await (key, day) in group { if let day { out[key] = day } }
            return out
        }
        guard !Task.isCancelled, session == engine.sessionID else { return [:] }
        for (key, day) in found { known[key] = day.timeIntervalSince1970 }
        let now = Date().timeIntervalSince1970
        var out: [String: Date] = [:]
        for r in releases {
            let key = r.recommendationKey
            if let t = known[key] {
                // Noon of a day not over yet isn't later than now.
                out[key] = min(Date(timeIntervalSince1970: t), Date())
            } else {
                if listed[key] == nil { listed[key] = now }
                out[key] = Date(timeIntervalSince1970: listed[key] ?? now)
            }
        }
        preferences.saveDates(known, for: releaseDatesKey)
        preferences.saveDates(listed, for: firstListedKey)
        return out
    }

    /// "2026-11-20" (or "2026-11-20T00:00:00-08:00"): that day, at noon here.
    nonisolated static func day(_ text: String) -> Date? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    /// "Single", "EP", "Albüm": the kind written in a release's subtitle.
    private static func kind(of release: MediaItem) -> String {
        let parts = release.subtitle.components(separatedBy: " • ")
        let artists = Set(release.artists.map(\.name))
        return parts.first { p in !artists.contains(p) && Int(p) == nil && !p.isEmpty } ?? ""
    }
}
