import Foundation

/// A snapshot sharing the store's array until the next mutation. Moving the playhead
/// only changes the slice. Project absolute indices when SwiftUI requests a row.
struct QueuePanelRows: RandomAccessCollection {
    struct Change: Equatable {
        let revision: UInt64
        let first: Int
        let count: Int
    }

    /// SwiftUI can enumerate identities without projecting every full QueueEntry.
    struct Reference {
        let key: UInt64
        let position: Int
    }

    var upcoming: LazyMapCollection<Range<Int>, Reference> {
        indices.dropFirst().lazy.map { i in
            Reference(key: rows[rows.startIndex + i].rowKey, position: i)
        }
    }

    private let rows: ArraySlice<QueueEntry>
    let change: Change
    let ratingRevision: UInt64

    init(items: [QueueEntry] = [], index: Int = 0, revision: UInt64 = 0, ratingRevision: UInt64 = 0) {
        self.ratingRevision = ratingRevision
        rows = items.indices.contains(index) ? items[index...] : []
        change = Change(revision: revision, first: rows.startIndex, count: rows.count)
    }

    var startIndex: Int { 0 }
    var endIndex: Int { rows.count }

    subscript(position: Int) -> QueueEntry {
        let absolute = rows.startIndex + position
        var row = rows[absolute]
        row.index = absolute
        row.selected = position == 0
        return row
    }
}

/// The play queue's list and the rules for changing it: what the listener puts in it
/// ("Sıraya Ekle", "Sıradaki Olarak Çal"), "Sıradan Kaldır", "Sırayı Boşalt", shuffling,
/// and how a list or a radio is filled in (disliked songs left out, a radio's cleanup).
///
/// QueueCoordinator owns this value. PlaybackController publishes the visible rows.
struct QueueStore {
    /// Every song in order, those already played included.
    private(set) var items: [QueueEntry] = []
    // Refresh metadata without triggering a queue movement animation.
    private var ratingRevision: UInt64 = 0
    private var revision: UInt64 = 0
    private var lastKey: UInt64 = 0

    private mutating func identified(_ input: [QueueEntry]) -> [QueueEntry] {
        var rows = input
        for i in rows.indices {
            lastKey += 1
            rows[i].rowKey = lastKey
        }
        return rows
    }

    /// A delayed menu action must never match a row in the next account.
    mutating func resetAccount() {
        let previousKey = lastKey
        self = QueueStore()
        lastKey = previousKey
    }

    /// Resolve only when the action runs. A shifted row may still be upcoming,
    /// but a removed, playing or previously played row is no longer actionable.
    func upcomingIndex(for rowKey: UInt64) -> Int? {
        guard rowKey != 0, items.indices.contains(index) else { return nil }
        return items[(index + 1)...].firstIndex { $0.rowKey == rowKey }
    }

    mutating func replaceItems(_ rows: [QueueEntry]) {
        revision &+= 1
        items = identified(rows)
    }

    mutating func updateRating(_ videoId: String, status: LikeStatus) {
        for i in items.indices where items[i].videoId == videoId && items[i].like != status {
            items[i].like = status
            ratingRevision &+= 1
        }
    }

    /// The song playing (or shown, paused).
    var index = 0
    /// The list's next page, while there is one.
    var continuation: String?
    /// A radio YouTube Music builds around a song (arranged when the cleanup is on).
    var isRadio = false
    /// "Sırayı Boşalt" was used: no list page or radio is filled in after the current song
    /// until something new is played; what the listener adds still plays.
    var upNextCleared = false
    /// Disliked artists whose own list this is (their album, their songs): asked for, so it
    /// plays. Only their songs disliked one by one are passed over in it.
    private(set) var asked: Set<String> = []
    /// A running number for added songs' identity in lists.
    private var addedCount = 0

    /// Whether anything comes after the current song.
    var hasUpcoming: Bool { index + 1 < items.count }

    /// The current song is the last one.
    var isAtLast: Bool { items.indices.contains(index) && index == items.count - 1 }

    /// Where the songs the listener added after the current one end.
    var addedEnd: Int {
        var at = index + 1
        while at < items.count, items[at].added != nil { at += 1 }
        return min(at, items.count)
    }

    var panelRows: QueuePanelRows {
        QueuePanelRows(items: items, index: index, revision: revision, ratingRevision: ratingRevision)
    }

    // MARK: The listener's own changes

    /// Puts songs right after the current song (`next`) or after the songs added before
    /// them. Returns where they went in; nil when nothing is playing.
    @discardableResult
    mutating func enqueue(_ rows: [QueueEntry], next: Bool) -> Int? {
        guard !rows.isEmpty, items.indices.contains(index) else { return nil }
        let marked = rows.map { row -> QueueEntry in
            var e = row
            addedCount += 1
            lastKey += 1
            e.rowKey = lastKey
            e.added = "added-\(addedCount)-\(e.videoId ?? e.title)"
            e.selected = false
            return e
        }
        let at = next ? index + 1 : addedEnd
        revision &+= 1
        items.insert(contentsOf: marked, at: at)
        return at
    }

    /// Takes out a song still to come; nil for the current one or one already played.
    mutating func remove(at i: Int) -> QueueEntry? {
        guard i > index, items.indices.contains(i) else { return nil }
        revision &+= 1
        return items.remove(at: i)
    }

    /// Everything after the current song goes, and nothing is filled in after it until
    /// something new is played. Returns how many songs went; nil when nothing is playing.
    mutating func clearUpcoming() -> Int? {
        guard items.indices.contains(index) else { return nil }
        let dropped = items.count - index - 1
        if dropped > 0 {
            revision &+= 1
            items = Array(items[...index])
        }
        continuation = nil
        upNextCleared = true
        return dropped
    }

    /// Shuffles what comes after the songs the listener added (they keep their places).
    /// False when there is nothing to shuffle.
    mutating func shuffleUpcoming() -> Bool {
        let end = addedEnd
        guard end < items.count else { return false }
        revision &+= 1
        items = Array(items[..<end]) + Array(items[end...]).shuffled()
        return true
    }

    /// A song just disliked leaves what comes up (the current one stays). True when the
    /// list changed.
    mutating func dropUpcoming(videoId: String) -> Bool {
        dropUpcoming { $0.videoId == videoId }
    }

    /// The same for an artist just disliked; what the listener added stays.
    mutating func dropUpcoming(artistId: String) -> Bool {
        dropUpcoming { $0.added == nil && $0.artists?.contains { $0.id == artistId } == true }
    }

    private mutating func dropUpcoming(_ leaves: (QueueEntry) -> Bool) -> Bool {
        var kept: [QueueEntry] = []
        var newIndex = index
        for (i, e) in items.enumerated() {
            if i > index, leaves(e) { continue }
            kept.append(e)
            if i == index { newIndex = kept.count - 1 }
        }
        guard kept.count != items.count else { return false }
        revision &+= 1
        items = kept
        index = newIndex
        return true
    }

    // MARK: Going back and starting over

    /// Disliked, or by a disliked artist.
    static func isLeftOut(_ e: QueueEntry, _ disliked: Set<String>) -> Bool {
        e.like == .dislike || e.videoId.map(disliked.contains) == true
            || (!disliked.isEmpty && e.artists?.contains { disliked.contains($0.id) } == true)
    }

    /// The disliked artists who are in every row of a list: it is theirs (see `asked`).
    static func owners(of rows: [QueueEntry], disliked: Set<String>) -> Set<String> {
        guard !disliked.isEmpty, let first = rows.first else { return [] }
        var all = Set((first.artists ?? []).map(\.id)).intersection(disliked)
        for row in rows.dropFirst() where !all.isEmpty { all.formIntersection((row.artists ?? []).map(\.id)) }
        return all
    }

    /// The song before the current one that isn't disliked; nil when there is none.
    func previousIndex(disliked: Set<String>) -> Int? {
        guard items.indices.contains(index) else { return nil }
        let disliked = disliked.subtracting(asked)
        return items[..<index].lastIndex { !Self.isLeftOut($0, disliked) }
    }

    /// Where the list starts over (repeat all): its first song that isn't disliked.
    func firstIndex(disliked: Set<String>) -> Int {
        let disliked = disliked.subtracting(asked)
        return items.firstIndex { !Self.isLeftOut($0, disliked) } ?? 0
    }

    // MARK: Filling the queue

    /// Disliked songs out of a freshly built list, keeping the one asked for (`keep`).
    /// Returns the list and where the kept song is in it.
    static func withoutDisliked(_ entries: [QueueEntry], keep keepIndex: Int?,
                                disliked: Set<String>) -> ([QueueEntry], Int) {
        var out: [QueueEntry] = []
        var newIndex = 0
        for (i, e) in entries.enumerated() {
            if i == keepIndex { newIndex = out.count; out.append(e); continue }
            if isLeftOut(e, disliked) { continue }
            out.append(e)
        }
        return (out, newIndex)
    }

    /// A freshly built queue: disliked songs out and, in a radio (when `curate`, the
    /// setting, is on), the cleanup over what comes after the song asked for. Notes
    /// whether it is a radio; the caller puts the result in place.
    mutating func arranged(_ q: WatchQueue, keep keepIndex: Int?, disliked: Set<String>,
                           curate: Bool) -> ([QueueEntry], Int) {
        isRadio = q.radio ?? false
        asked = q.items.count > 1 && !isRadio ? Self.owners(of: q.items, disliked: disliked) : []
        let disliked = disliked.subtracting(asked)
        let (list, at) = Self.withoutDisliked(q.items, keep: keepIndex, disliked: disliked)
        guard isRadio && curate, list.indices.contains(at) else { return (list, at) }
        let head = Array(list[...at])
        return (head + QueueCurator.arrange(pending: Array(list[(at + 1)...]), fixed: head), at)
    }

    /// Adds rows to the end. In a radio (when `curate` is on) the cleanup runs over
    /// everything still to come, so uploads stay behind the official songs that arrive
    /// later; songs the listener added stay where they are, right after the current one.
    mutating func appendUpcoming(_ rows: [QueueEntry], disliked: Set<String>, curate: Bool,
                                 history: QueueCurator.History = .init()) {
        let disliked = disliked.subtracting(asked)
        let fresh = identified(Self.withoutDisliked(rows, keep: nil, disliked: disliked).0)
        guard isRadio && curate, items.indices.contains(index) else {
            if !fresh.isEmpty {
                revision &+= 1
                items.append(contentsOf: fresh)
            }
            return
        }
        let end = addedEnd
        let pending = Array(items[end...]) + fresh
        let tail = Array(items[history.count..<end])
        let arranged = QueueCurator.arrange(pending: pending, fixed: tail, history: history)
        guard !arranged.elementsEqual(items[end...], by: {
            $0.rowKey == $1.rowKey && $0.videoId == $1.videoId
        }) else { return }
        revision &+= 1
        items.replaceSubrange(end..., with: arranged)
    }
}
