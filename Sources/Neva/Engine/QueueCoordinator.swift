import Foundation

@MainActor
protocol QueueHost: AnyObject {
    var track: TrackInfo? { get }
    var repeatMode: RepeatMode { get }
    var hasAudioItem: Bool { get }
    var canBufferNext: Bool { get }
    func stream(for videoId: String) async throws -> ResolvedStream
    func prepareNext(_ stream: ResolvedStream)
    func discardNext()
    func publishQueue()
}

/// Coordinates asynchronous work around one live queue. QueueStore owns the
/// ordering rules. PlaybackController checks its play token before installing results.
@MainActor
final class QueueCoordinator {
    weak var host: (any QueueHost)?
    private let source: any CommandSource
    private let ratings: RatingStore
    private let defaults: UserDefaults
    private(set) var store = QueueStore()
    private let queuePages = InFlight<Void>()
    // Bound cycle detection independently of the size of the playback history.
    private var recentTokens: [String] = []
    private(set) var generation = 0
    private(set) var history = QueueCurator.History()
    private var indexing: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var lastStart: ContinuousClock.Instant?
    private var standbyDeadline: ContinuousClock.Instant?
    private var pending: (current: String, next: String, stream: ResolvedStream)?

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
        pending = nil
    }

    init(source: any CommandSource, ratings: RatingStore, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.source = source
        self.ratings = ratings
    }

    var nextID: String? {
        store.hasUpcoming ? store.items[store.index + 1].videoId : nil
    }

    private func invalidateQueue() {
        discardHistoryIndex()
        generation += 1
        queuePages.cancelAll()
        recentTokens.removeAll()
        cancelPreparation()
        standbyDeadline = nil
    }

    func resetAccount() {
        invalidateQueue()
        lastStart = nil
        store.resetAccount()
    }

    func select(_ index: Int) {
        cancelPreparation()
        standbyDeadline = nil
        store.index = index
        refreshHistoryIndex()
    }

    func beginLoading() {
        invalidateQueue()
        store.upNextCleared = false
    }

    func load(endpoint: String, context: String? = nil) async throws -> WatchQueue {
        let q = try await source.call("watchQueue", ["endpoint": endpoint, "context": context ?? ""], as: WatchQueue.self)
        guard !q.items.isEmpty else { throw StreamError.noFormat }
        return q
    }

    func install(_ q: WatchQueue, seed: MediaItem? = nil, shuffle: Bool = false) {
        invalidateQueue()
        store.upNextCleared = false
        var keep = min(max(0, q.current), q.items.count - 1)
        if let vid = seed?.videoId, q.items.indices.contains(keep), !Self.entryMatches(q.items[keep], videoId: vid) {
            if let match = q.items.firstIndex(where: { Self.entryMatches($0, videoId: vid) }) {
                keep = match
            }
        }
        // A list played as a whole starts with its first song that isn't disliked.
        if seed == nil, keep == 0, q.radio != true {
            let owners = QueueStore.owners(of: q.items, disliked: ratings.leftOut)
            let leftOut = ratings.leftOut.subtracting(owners)
            keep = q.items.firstIndex { !QueueStore.isLeftOut($0, leftOut) } ?? 0
        }
        var (list, current) = arranged(q, keep: keep)
        if shuffle && seed == nil && list.count > 1 {
            list.shuffle()
            current = 0
        } else if let seed, let vid = seed.videoId, list.indices.contains(current), list[current].videoId == vid {
            if !seed.title.isEmpty { list[current].title = seed.title }
            if !seed.artists.isEmpty { list[current].artists = seed.artists }
        }
        store.replaceItems(list)
        store.index = current
        if shuffle && seed != nil { _ = store.shuffleUpcoming() }
        store.continuation = q.continuation
        refreshHistoryIndex()
    }

    private static func entryMatches(_ entry: QueueEntry, videoId: String) -> Bool {
        entry.videoId == videoId || (entry.alt?.contains(where: { $0.videoId == videoId }) ?? false)
    }

    func historyQueue(for song: MediaItem) async -> WatchQueue? {
        guard let id = song.videoId else { return nil }
        return try? await load(endpoint: song.play ?? Self.watchJSON(id))
    }

    /// The saved list may no longer contain the song. Fall back to its radio.
    func rebuild(for entry: QueueEntry) async -> WatchQueue? {
        guard let id = entry.videoId else { return nil }
        let expected = generation
        if let endpoint = entry.endpoint, let q = try? await load(endpoint: endpoint),
           q.items.contains(where: { $0.videoId == id }) { return q }
        guard expected == generation else { return nil }
        return try? await load(endpoint: Self.watchJSON(id))
    }

    func restore(_ entry: QueueEntry, from queue: WatchQueue?) {
        invalidateQueue()
        store.upNextCleared = false
        if let id = entry.videoId, let queue,
           let matching = queue.items.firstIndex(where: { $0.videoId == id }) {
            let (list, current) = arranged(queue, keep: matching)
            if !list.isEmpty {
                store.replaceItems(list)
                store.continuation = queue.continuation
                store.index = list.firstIndex { $0.videoId == id } ?? min(max(0, current), list.count - 1)
                refreshHistoryIndex()
                return
            }
        }
        store.replaceItems([entry])
        store.index = 0
        store.continuation = nil
        store.isRadio = false
    }

    private static func watchJSON(_ videoId: String) -> String {
        "{\"watchEndpoint\":{\"videoId\":\"\(videoId)\"}}"
    }

    /// The songs a card stands for, ready for the queue. `single`: just that song, with
    /// what its own queue gives (large cover, album, rating); otherwise an album's or
    /// playlist's songs, a few pages at most, disliked ones left out.
    func queueRows(endpoint: String, single videoId: String? = nil) async -> [QueueEntry] {
        let expected = generation
        guard let q = try? await source.call("watchQueue", ["endpoint": endpoint, "context": ""], as: WatchQueue.self)
        else { return [] }
        guard expected == generation, !Task.isCancelled else { return [] }
        if let videoId {
            return q.items.first { $0.videoId == videoId }.map { [$0] } ?? []
        }
        var rows = q.items
        var token = q.continuation
        var seenTokens = Set<String>()
        while let t = token, seenTokens.count < 4, rows.count < 300, seenTokens.insert(t).inserted {
            guard let more = await continuationPage(t, generation: expected) else { break }
            guard expected == generation, !Task.isCancelled else { return [] }
            rows += more.items
            token = more.continuation
        }
        guard expected == generation, !Task.isCancelled else { return [] }
        var seen = Set<String>()
        return filtered(rows, keep: nil).0.filter { e in e.videoId.map { seen.insert($0).inserted } ?? false }
    }

    /// Puts songs in the queue: right after the current song (`next`, "Sıradaki Olarak
    /// Çal") or after the songs added before them ("Sıraya Ekle").
    func enqueue(_ rows: [QueueEntry], next: Bool) -> Bool {
        guard let at = store.enqueue(rows, next: next) else { return false }
        host?.publishQueue()
        if at == store.index + 1 { readyNext() }
        EngineLog.write("Kullanıcı: \(next ? "sıradaki olarak" : "sıraya") \(rows.count) şarkı eklendi (\(rows.first?.title ?? "?")\(rows.count > 1 ? "…" : ""))")
        return true
    }

    /// "Sıradan Kaldır" on a song in "Sıradaki".
    func removeFromQueue(index: Int) -> Bool {
        guard let gone = store.remove(at: index) else { return false }
        host?.publishQueue()
        if index == store.index + 1 { readyNext() }
        EngineLog.write("Kullanıcı: sıradan kaldırıldı: \(gone.title)")
        return true
    }

    /// "Sırayı Boşalt": everything after the current song goes, and nothing is filled in
    /// after it (no next page, no radio) until something new is played.
    func clearUpcoming() -> Bool {
        guard let dropped = store.clearUpcoming() else { return false }
        invalidateQueue()
        host?.discardNext()
        host?.publishQueue()
        EngineLog.write("Kullanıcı: sıra boşaltıldı (\(dropped) şarkı)")
        return true
    }

    func shuffle() {
        guard store.shuffleUpcoming() else { return }
        host?.publishQueue()
        readyNext()
    }

    func ratingDidCommit(_ videoId: String, status: LikeStatus) {
        store.updateRating(videoId, status: status)
        let previous = nextID
        if status == .dislike { _ = store.dropUpcoming(videoId: videoId) }
        if nextID != previous { readyNext() }
        host?.publishQueue()
    }

    /// A song hidden without a rating leaves what comes up, as a disliked one does.
    func leaveOut(_ videoId: String) -> Bool { leaveOut { $0.dropUpcoming(videoId: videoId) } }

    /// The songs of an artist just disliked leave it too.
    func leaveOut(artistId: String) -> Bool { leaveOut { $0.dropUpcoming(artistId: artistId) } }

    private func leaveOut(_ drop: (inout QueueStore) -> Bool) -> Bool {
        let previous = nextID
        guard drop(&store) else { return false }
        if nextID != previous { readyNext() }
        host?.publishQueue()
        return true
    }

    // MARK: - Radio cleanup

    func discardHistoryIndex() {
        indexing?.cancel()
        indexing = nil
        history = .init()
    }

    /// Queue edits affect only future rows. A backward jump can put an
    /// indexed row back in that editable range, so forget the prefix then.
    func refreshHistoryIndex() {
        guard store.isRadio, !store.upNextCleared, store.index > 500,
              store.items.indices.contains(store.index), curateRadio else {
            discardHistoryIndex()
            return
        }
        if history.count > store.index { discardHistoryIndex() }
        guard indexing == nil, history.count < store.index else { return }
        if !extendHistory() { return }
        indexing = Task(priority: .utility) { [weak self] in
            while true {
                await Task.yield()
                guard !Task.isCancelled, let self else { return }
                if !self.extendHistory() {
                    self.indexing = nil
                    return
                }
            }
        }
    }

    private func extendHistory() -> Bool {
        let end = min(history.count + 25, store.index)
        for i in history.count..<end { history.add(store.items[i]) }
        return end < store.index
    }

    /// Radios are arranged (official versions first…) unless switched off in Ayarlar.
    private var curateRadio: Bool {
        defaults.object(forKey: "curateRadio") as? Bool ?? true
    }

    /// A freshly built queue: disliked songs out and, in a radio, the cleanup (QueueStore).
    private func arranged(_ q: WatchQueue, keep keepIndex: Int?) -> ([QueueEntry], Int) {
        store.arranged(q, keep: keepIndex, disliked: ratings.leftOut, curate: curateRadio)
    }

    /// Adds rows to the end of the queue, arranged in a radio (QueueStore).
    private func appendUpcoming(_ rows: [QueueEntry]) {
        let previous = nextID
        refreshHistoryIndex()
        store.appendUpcoming(rows, disliked: ratings.leftOut, curate: curateRadio, history: history)
        // Paging may provide the first successor or reorder a radio's next song.
        if nextID != previous { readyNext(delayed: true) }
    }

    /// Drops disliked songs from a freshly built queue (keeping the one asked for).
    private func filtered(_ entries: [QueueEntry], keep keepIndex: Int?) -> ([QueueEntry], Int) {
        let leftOut = ratings.leftOut
        return QueueStore.withoutDisliked(entries, keep: keepIndex,
                                          disliked: leftOut.subtracting(QueueStore.owners(of: entries, disliked: leftOut)))
    }

    /// The list's next page. A page whose songs were all there already (or left out) is
    /// followed by the next one, three pages at most.
    func loadMoreQueue() async {
        let generation = self.generation
        guard store.continuation != nil else { return }
        await queuePages.run(String(generation)) { [weak self] in
            guard let self, self.generation == generation else { return }
            await self.fetchQueuePages(generation: generation)
        }
    }

    /// One retry for a failed read. A failed page never consumes its cursor.
    private func continuationPage(_ token: String, generation expected: Int) async -> WatchQueue? {
        for attempt in 0...1 {
            guard !Task.isCancelled, generation == expected else { return nil }
            do {
                return try await source.call("queueMore", ["token": token], as: WatchQueue.self)
            } catch is CancellationError {
                return nil
            } catch {
                guard attempt == 0, generation == expected, !Task.isCancelled else { return nil }
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return nil }
            }
        }
        return nil
    }

    private func fetchQueuePages(generation: Int) async {
        for _ in 0..<3 {
            guard let token = store.continuation,
                  let more = await continuationPage(token, generation: generation),
                  !Task.isCancelled, generation == self.generation, store.continuation == token else { return }
            recentTokens.append(token)
            if recentTokens.count > 16 { recentTokens.removeFirst() }
            store.continuation = more.continuation.flatMap { recentTokens.contains($0) ? nil : $0 }
            guard !more.items.isEmpty else { continue }
            let before = store.items.count
            // Curated radio already handles alternate versions in QueueCurator.
            let rows = store.isRadio && !curateRadio ? unseenRadioRows(more.items) : more.items
            appendUpcoming(rows)
            host?.publishQueue()
            if store.items.count > before { return }
        }
    }

    private func unseenRadioRows(_ rows: [QueueEntry]) -> [QueueEntry] {
        var known = Set(store.items.lazy.dropFirst(history.count).compactMap(\.videoId))
        return rows.filter { row in
            guard let id = row.videoId, !history.ids.contains(id) else { return false }
            return known.insert(id).inserted
        }
    }

    /// Foreground advancement and background preparation share both reads.
    /// A retained cursor always takes precedence over switching to radio.
    func ensureUpcoming() async {
        let expected = generation
        guard !store.upNextCleared, store.isAtLast, !Task.isCancelled else { return }
        if store.continuation != nil { await loadMoreQueue() }
        guard expected == generation, store.continuation == nil, !Task.isCancelled,
              store.isAtLast, host?.repeatMode != .all,
              let vid = store.items[store.index].videoId else { return }
        await queuePages.run("radio-\(expected)-\(store.index)") { [weak self] in
            await self?.fillRadio(vid, expected: expected)
        }
    }

    private func fillRadio(_ vid: String, expected: Int) async {
        for attempt in 0..<4 {
            guard stillAtEnd(vid, expected: expected) else { return }
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000) }
            guard stillAtEnd(vid, expected: expected) else { return }
            guard let q = try? await source.call("watchQueue", ["endpoint": Self.watchJSON(vid), "context": ""],
                                                as: WatchQueue.self) else { continue }
            guard stillAtEnd(vid, expected: expected) else { return }
            let upcoming = unseenRadioRows(filtered(q.items, keep: nil).0)
            guard !upcoming.isEmpty || q.continuation != nil else { return }
            store.isRadio = true
            recentTokens.removeAll()
            store.continuation = q.continuation
            appendUpcoming(upcoming)
            host?.publishQueue()
            if store.isAtLast, store.continuation != nil { await loadMoreQueue() }
            return
        }
    }

    private func stillAtEnd(_ id: String, expected: Int) -> Bool {
        !Task.isCancelled && generation == expected && !store.upNextCleared && store.continuation == nil &&
            host?.repeatMode != .all && store.isAtLast && store.items[store.index].videoId == id
    }

    func fillRestoredQueue() {
        let expected = generation
        Task {
            guard generation == expected else { return }
            await ensureUpcoming()
        }
    }

    func afterStart(_ videoId: String, now: ContinuousClock.Instant = .now) {
        // Count resolution and late paging towards the same settling interval.
        let rapid = lastStart.map { now - $0 < .seconds(1) } ?? false
        lastStart = now
        standbyDeadline = now + .seconds(rapid ? 3 : 1)
        if store.index >= store.items.count - 3 {
            let expected = generation
            Task {
                guard expected == generation else { return }
                if store.isAtLast { await ensureUpcoming() }
                else { await loadMoreQueue() }
            }
        }
        prepare(after: videoId, delayed: true)
    }

    func repeatChanged(from previous: RepeatMode) {
        if host?.repeatMode == .one {
            cancelPreparation()
            host?.discardNext()
        } else if previous == .one, standbyDeadline != nil {
            readyNext(delayed: true)
        }
    }

    private func readyNext(delayed: Bool = false) {
        guard let host, host.hasAudioItem, let current = host.track?.videoId, host.repeatMode != .one else { return }
        prepare(after: current, delayed: delayed)
    }

    /// Resolve immediately, but avoid filling the standby player while skipping.
    /// Explicit queue edits replace the prepared song without the delay.
    private func prepare(after current: String, delayed: Bool) {
        cancelPreparation()
        guard host?.repeatMode != .one, let next = nextID else {
            if !delayed { host?.discardNext() }
            return
        }
        preparation = Task { [weak self] in
            guard !Task.isCancelled, let host = self?.host, host.repeatMode != .one,
                  host.track?.videoId == current, self?.nextID == next,
                  let stream = try? await host.stream(for: next),
                  !Task.isCancelled, let self, host.track?.videoId == current,
                  host.repeatMode != .one, self.nextID == next else { return }
            if delayed {
                self.pending = (current, next, stream)
                self.prepareIfDue()
            } else {
                host.prepareNext(stream)
            }
        }
    }

    /// Reuse the player's existing position ticks. A paused or buffering player
    /// leaves the resolved stream pending until playback actually progresses.
    func prepareIfDue(now: ContinuousClock.Instant = .now) {
        guard let pending, let standbyDeadline, now >= standbyDeadline else { return }
        guard let host, host.hasAudioItem, host.repeatMode != .one,
              host.track?.videoId == pending.current, nextID == pending.next else {
            self.pending = nil
            return
        }
        guard host.canBufferNext else { return }
        self.pending = nil
        guard pending.stream.expires > Date() else { return }
        host.prepareNext(pending.stream)
        if EngineLog.enabled, let lastStart {
            EngineLog.write("Sıradaki oynatıcıya verildi (+\(EngineLog.ms(since: lastStart)))")
        }
    }
}
