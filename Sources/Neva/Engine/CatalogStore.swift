import Foundation

/// Account-scoped in-memory results shared by multiple pages. PageCache owns
/// complete pages. This store keeps only the smaller lookups used to build them.
@MainActor
final class CatalogStore {
    private let source: any CommandSource
    private let videoDurationGate: DurationGate
    private var accountEpoch = 0

    init(source: any CommandSource, videoDurationConcurrency: Int = 2) {
        self.source = source
        self.videoDurationGate = DurationGate(limit: max(1, videoDurationConcurrency))
    }

    func clear() {
        accountEpoch += 1
        pages.cancelAll()
        artists.cancelAll()
        uploads.cancelAll()
        subscriptionFeed = nil
        for batch in photoBatches.values { batch.task.cancel() }
        photoBatches.removeAll()
        videoDurationReads.cancelAll()
        videoDurationGate.cancelAll()
        photosResume = nil
        channelPhotoCache.trim(to: 0)
        setlistCache.trim(to: 0)
        videoDurationCache.trim(to: 0)
        clearSuggestions()
    }

    func trimForMemoryPressure(critical: Bool) {
        channelPhotoCache.trim(to: critical ? 0 : channelPhotoCache.count / 2)
        setlistCache.trim(to: critical ? 0 : setlistCache.count / 2)
        videoDurationCache.trim(to: critical ? 0 : videoDurationCache.count / 2)
        if critical {
            clearSuggestions()
            subscriptionFeed = nil
        }
    }

    func clearSuggestions() {
        suggestionCache = [:]
        suggestionOrder = []
    }

    private func call<T: Decodable>(_ name: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let epoch = accountEpoch
        try Task.checkCancellation()
        let result = try await source.call(name, args, as: type)
        try Task.checkCancellation()
        guard epoch == accountEpoch else { throw CancellationError() }
        return result
    }

    enum Page: Hashable {
        case browse(String, params: String?, region: String?)
        case search(String, params: String?)
        case globalCharts
    }

    private let pages = SharedReads<Page, BrowsePage>()
    private let artists = SharedReads<String, [MediaItem]>()

    /// Only read commands enter this path. The regional endpoint and its
    /// parameters are part of the key, even when both pages have the same ID.
    func page(_ request: Page, force: Bool = false) async throws -> BrowsePage {
        let epoch = accountEpoch
        let result = try await pages.value(for: request, force: force) { [self] in
            switch request {
            case let .browse(id, params, region):
                if let region {
                    return try await call("browseIn", ["browseId": id, "params": params ?? "", "gl": region])
                }
                var args: [String: Any] = ["browseId": id]
                if let params { args["params"] = params }
                return try await call("browse", args)
            case let .search(query, params):
                var args: [String: Any] = ["query": query]
                if let params { args["params"] = params }
                return try await call("search", args)
            case .globalCharts:
                return try await call("globalCharts")
            }
        }
        guard epoch == accountEpoch else { throw CancellationError() }
        return result
    }

    func subscribedArtists() async throws -> [MediaItem] {
        let epoch = accountEpoch
        let result = try await artists.value(for: "subscriptions") { [self] in
            try await call("subscriptions")
        }
        guard epoch == accountEpoch else { throw CancellationError() }
        return result
    }

    /// The search field's latest suggestions, by text (in memory; reset with the account).
    private var suggestionCache: [String: SearchSuggestions] = [:]
    private var suggestionOrder: [String] = []

    /// Suggestions for the search field. The last 20 texts' are kept in memory, so deleting
    /// back over what was typed asks for nothing again.
    func searchSuggestions(_ query: String) async throws -> SearchSuggestions {
        let key = query.lowercased()
        if let kept = suggestionCache[key] { return kept }
        let found: SearchSuggestions = try await call("searchSuggestions", ["query": query])
        suggestionCache[key] = found
        suggestionOrder.removeAll { $0 == key }
        suggestionOrder.append(key)
        while suggestionOrder.count > 20 { suggestionCache[suggestionOrder.removeFirst()] = nil }
        return found
    }

    /// Latest uploads of the channels the account follows, newest first. Shared for 5
    /// minutes by the home page, the new releases page and the bell (one request at a time);
    /// when YouTube answers with nothing, the last good feed stands in.
    func youtubeSubscriptions() async throws -> YouTubeFeed {
        if let kept = subscriptionFeed, Date().timeIntervalSince(kept.at) < 5 * 60 { return kept.feed }
        let epoch = accountEpoch
        let result = try await uploads.value(for: "ytSubscriptions") { [self] in
            try await loadUploads()
        }
        guard epoch == accountEpoch else { throw CancellationError() }
        return result
    }

    private func loadUploads() async throws -> YouTubeFeed {
        let epoch = accountEpoch
        do {
            let feed: YouTubeFeed = try await call("ytSubscriptions")
            guard epoch == accountEpoch else { throw CancellationError() }
            if !feed.items.isEmpty {
                subscriptionFeed = (feed, Date())
                return feed
            }
            EngineLog.write("Abonelik akışı boş geldi (\(feed.summary ?? "?"))"
                            + (subscriptionFeed != nil ? "; öncekiyle devam" : ""))
            return subscriptionFeed?.feed ?? feed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard epoch == accountEpoch else { throw CancellationError() }
            EngineLog.write("Abonelik akışı alınamadı: \(error.localizedDescription)"
                            + (subscriptionFeed != nil ? "; öncekiyle devam" : ""))
            if let kept = subscriptionFeed { return kept.feed }
            throw error
        }
    }

    private var subscriptionFeed: (feed: YouTubeFeed, at: Date)?
    private let uploads = SharedReads<String, YouTubeFeed>()

    /// Channels' own square pictures (their avatars on regular YouTube), by channel id;
    /// the most recently used addresses stay in memory. Channels without one are left out.
    /// `retry`: channels YouTube turned away are asked once more, a moment later (the home
    /// page doesn't wait for that: they're asked again on its next build).
    func channelPhotos(_ ids: [String], retry: Bool = true) async -> [String: String] {
        let epoch = accountEpoch
        // The requested batch may exceed the cache capacity. Keep its full
        // result independently so eviction cannot hide a requested picture.
        var photos: [String: String] = [:]
        var missing = Set<String>()
        for id in ids where id.hasPrefix("UC") {
            if let url = channelPhotoCache.value(for: id) {
                if !url.isEmpty { photos[id] = url }
            } else {
                missing.insert(id)
            }
        }
        // The script reads 30 channels per call: the rest in further calls, side by side.
        guard !missing.isEmpty else { return photos }
        // Turned away moments ago: the home page's next step goes on without them, rather
        // than spend its time on more refusals.
        if !retry, let photosResume, ContinuousClock.now < photosResume { return photos }
        var results = await readChannelPhotos(Array(missing))
        guard epoch == accountEpoch, !Task.isCancelled else { return [:] }
        // Channels that couldn't be read (YouTube now and then turns away a burst of them):
        // once more, a moment later.
        let read = Set(results.flatMap(\.keys))
        let unread = missing.filter { !read.contains($0) }
        if retry, !unread.isEmpty {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard epoch == accountEpoch, !Task.isCancelled else { return [:] }
            let again = await readChannelPhotos(Array(unread))
            let readAgain = again.reduce(0) { $0 + $1.count }
            EngineLog.write("Kanal fotoğrafları yeniden denendi: \(unread.count) kanal, \(readAgain) okundu")
            results += again
        }
        guard epoch == accountEpoch, !Task.isCancelled else { return [:] }
        for found in results {
            for (id, url) in found {
                if let url, !url.isEmpty { photos[id] = url }
            }
        }
        let count = results.reduce(0) { $0 + $1.count }
        let pictures = results.reduce(0) { $0 + $1.values.filter { $0 != nil }.count }
        EngineLog.write("Kanal fotoğrafları: \(missing.count) istendi, \(count) okundu, \(pictures) fotoğraf")
        return photos
    }

    /// The channel was read and has no picture. False for one that couldn't be read
    /// (YouTube turned the request away): nothing is known about it yet.
    func hasNoPhoto(_ id: String) -> Bool { channelPhotoCache.value(for: id) == "" }

    /// One task per batch, indexed by channel so overlapping callers can also
    /// join a subset (or span multiple 30-channel batches).
    @MainActor
    private final class PhotoBatch {
        let id = UUID()
        let channels: [String]
        let task: Task<[String: String?], Never>
        var readers = 0

        init(_ channels: [String], task: Task<[String: String?], Never>) {
            self.channels = channels
            self.task = task
        }
    }
    private var photoBatches: [String: PhotoBatch] = [:]

    private func readChannelPhotos(_ ids: [String]) async -> [[String: String?]] {
        guard !Task.isCancelled else { return [] }
        let epoch = accountEpoch
        var waiting: [UUID: PhotoBatch] = [:]
        var fresh: [String] = []
        var cached: [String: String?] = [:]
        for id in ids {
            if let batch = photoBatches[id] {
                waiting[batch.id] = batch
            } else if let url = channelPhotoCache.value(for: id) {
                // A concurrent request may have finished during the retry delay.
                cached[id] = .some(url.isEmpty ? nil : url)
            } else {
                fresh.append(id)
            }
        }
        for start in stride(from: 0, to: fresh.count, by: 30) {
            let channels = Array(fresh[start..<min(start + 30, fresh.count)])
            let batch = PhotoBatch(channels, task: Task { [self] in
                defer {
                    if epoch == accountEpoch, !Task.isCancelled {
                        for id in channels { photoBatches[id] = nil }
                    }
                }
                do {
                    var found = try await call("channelPhotos", ["ids": channels], as: [String: String?].self)
                    if let left = found.removeValue(forKey: "_busy") ?? nil {
                        photosResume = ContinuousClock.now + Self.photoPause
                        EngineLog.write("Kanal fotoğrafları: YouTube yoğun, \(left) kanal sonraya kaldı")
                    }
                    if let why = found.removeValue(forKey: "_why") ?? nil {
                        EngineLog.write("Kanal fotoğrafı okunamadı: \(why)")
                    }
                    for id in channels {
                        if let url = found[id] { channelPhotoCache.insert(url ?? "", for: id) }
                    }
                    return found
                } catch is CancellationError {
                    return [:]
                } catch {
                    EngineLog.write("Kanal fotoğrafları alınamadı (\(channels.count)): \(error.localizedDescription)")
                    return [:]
                }
            })
            for id in channels { photoBatches[id] = batch }
            waiting[batch.id] = batch
        }
        let batches = Array(waiting.values)
        for batch in batches { batch.readers += 1 }
        return await withTaskCancellationHandler {
            var results = cached.isEmpty ? [] : [cached]
            let requested = Set(ids)
            for batch in batches {
                let result = await batch.task.value
                guard epoch == accountEpoch, !Task.isCancelled else { return [] }
                results.append(result.filter { requested.contains($0.key) })
            }
            return results
        } onCancel: {
            Task { @MainActor in
                for batch in batches {
                    batch.readers -= 1
                    if batch.readers == 0 {
                        batch.task.cancel()
                        for id in batch.channels where self.photoBatches[id] === batch {
                            self.photoBatches[id] = nil
                        }
                    }
                }
            }
        }
    }

    /// After a 429 the home page's photo reads (`retry: false`) rest until then; YouTube
    /// answered again within about five seconds in the logs.
    private var photosResume: ContinuousClock.Instant?
    private static let photoPause: Duration = .seconds(5)

    /// "" for a channel looked up without a picture (so it isn't asked again).
    private let channelPhotoCache = LRUCache<String>(limit: 1_000)

    /// A long video's set list (its chapters, description or comments), kept until eviction.
    func tracklist(videoId: String, duration: Double) async -> Setlist? {
        if let kept = setlistCache.value(for: videoId) { return kept }
        do {
            let found = try await call("tracklist", ["videoId": videoId, "duration": duration], as: Setlist.self)
            setlistCache.insert(found, for: videoId)
            let looked = found.why.map { " (" + $0 + ")" } ?? ""
            EngineLog.write("Set listesi \(videoId): \(found.entries.count) parça, kaynak \(found.source ?? "yok")\(looked)")
            return found
        } catch {
            EngineLog.write("Set listesi alınamadı \(videoId): \(error.localizedDescription)")
            return nil
        }
    }
    private let setlistCache = LRUCache<Setlist>(limit: 100)

    /// A video's cached duration ("4:25", "1:02:33") if already known; nil if not yet looked
    /// up or if the video had no duration.
    func cachedVideoDuration(_ videoId: String) -> String? {
        guard let kept = videoDurationCache.value(for: videoId), !kept.isEmpty else { return nil }
        return kept
    }

    /// A video's duration ("4:25", "1:02:33") when its card came without one. Looked up at
    /// low priority behind a small dedicated concurrency limit so it never saturates
    /// `RequestGate.shared` or delays playback/page loads, deduplicated across cards,
    /// and cached in memory until eviction or account change.
    func videoDuration(_ videoId: String) async -> String? {
        if let kept = videoDurationCache.value(for: videoId) {
            return kept.isEmpty ? nil : kept
        }
        let epoch = accountEpoch
        let found: String? = (try? await videoDurationReads.value(for: videoId) { [self] in
            guard await videoDurationGate.acquire() else { throw CancellationError() }
            defer { videoDurationGate.release() }
            try Task.checkCancellation()
            guard epoch == accountEpoch else { throw CancellationError() }
            if let kept = videoDurationCache.value(for: videoId) {
                return kept.isEmpty ? nil : kept
            }
            return try await RequestGate.Priority.$forced.withValue(.normal) {
                let map = try await call("videoDurations", ["videoIds": [videoId]], as: [String: String?].self)
                guard epoch == accountEpoch else { throw CancellationError() }
                if let entry = map[videoId] {
                    let value = entry ?? ""
                    videoDurationCache.insert(value, for: videoId)
                    return value.isEmpty ? nil : value
                }
                return nil
            }
        }) ?? nil
        guard epoch == accountEpoch, !Task.isCancelled else { return nil }
        return found
    }

    /// Bounded, cancellation-aware concurrency gate for background video-duration reads.
    /// Keeps `RequestGate.shared`'s per-host slots free for high-priority playback and
    /// navigation while dropping queued reads immediately when their last viewer leaves.
    @MainActor
    private final class DurationGate {
        private let limit: Int
        private var active = 0
        private var waiting: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

        init(limit: Int) {
            self.limit = max(1, limit)
        }

        func acquire() async -> Bool {
            guard !Task.isCancelled else { return false }
            if active < limit {
                active += 1
                return true
            }
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    waiting.append((id, continuation))
                }
            } onCancel: {
                Task { @MainActor in self.cancel(id) }
            }
        }

        func release() {
            if !waiting.isEmpty {
                let next = waiting.removeFirst()
                next.continuation.resume(returning: true)
            } else {
                active = max(0, active - 1)
            }
        }

        func cancelAll() {
            let pending = waiting
            waiting.removeAll()
            for entry in pending { entry.continuation.resume(returning: false) }
        }

        private func cancel(_ id: UUID) {
            guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
            let entry = waiting.remove(at: i)
            entry.continuation.resume(returning: false)
        }
    }

    /// "" for a video looked up without a duration (so it isn't asked again).
    private let videoDurationCache = LRUCache<String>(limit: 2_000)
    private let videoDurationReads = SharedReads<String, String?>()
}
