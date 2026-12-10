import Foundation

/// The play queue's list and the rules for changing it: what the listener puts in it
/// ("Sıraya Ekle", "Sıradaki Olarak Çal"), "Sıradan Kaldır", "Sırayı Boşalt", shuffling,
/// and how a list or a radio is filled in (disliked songs left out, a radio's cleanup).
///
/// A plain value: no network, no player, no saving. YTMusic owns one, does the fetching
/// and the playing around it, and shows `snapshot` to the views (its `queue`).
struct QueueStore {
    /// Every song in order, those already played included.
    var items: [QueueEntry] = []
    /// The song playing (or shown, paused).
    var index = 0
    /// The list's next page, while there is one.
    var continuation: String?
    /// A radio YouTube Music builds around a song (arranged when the cleanup is on).
    var isRadio = false
    /// "Sırayı Boşalt" was used: no list page or radio is filled in after the current song
    /// until something new is played; what the listener adds still plays.
    var upNextCleared = false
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

    /// The list as the views show it: each song numbered, the current one marked.
    var snapshot: [QueueEntry] {
        var out = items
        for i in out.indices {
            out[i].index = i
            out[i].selected = i == index
        }
        return out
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
            e.added = "added-\(addedCount)-\(e.videoId ?? e.title)"
            e.selected = false
            return e
        }
        let at = next ? index + 1 : addedEnd
        items.insert(contentsOf: marked, at: at)
        return at
    }

    /// Takes out a song still to come; nil for the current one or one already played.
    mutating func remove(at i: Int) -> QueueEntry? {
        guard i > index, items.indices.contains(i) else { return nil }
        return items.remove(at: i)
    }

    /// Everything after the current song goes, and nothing is filled in after it until
    /// something new is played. Returns how many songs went; nil when nothing is playing.
    mutating func clearUpcoming() -> Int? {
        guard items.indices.contains(index) else { return nil }
        let dropped = items.count - index - 1
        items = Array(items[...index])
        continuation = nil
        upNextCleared = true
        return dropped
    }

    /// Shuffles what comes after the songs the listener added (they keep their places).
    /// False when there is nothing to shuffle.
    mutating func shuffleUpcoming() -> Bool {
        let end = addedEnd
        guard end < items.count else { return false }
        items = Array(items[..<end]) + Array(items[end...]).shuffled()
        return true
    }

    /// A song just disliked leaves what comes up (the current one stays). True when the
    /// list changed.
    mutating func dropUpcoming(videoId: String) -> Bool {
        var kept: [QueueEntry] = []
        var newIndex = index
        for (i, e) in items.enumerated() {
            if i > index, e.videoId == videoId { continue }
            kept.append(e)
            if i == index { newIndex = kept.count - 1 }
        }
        guard kept.count != items.count else { return false }
        items = kept
        index = newIndex
        return true
    }

    // MARK: Filling the queue

    /// Disliked songs out of a freshly built list, keeping the one asked for (`keep`).
    /// Returns the list and where the kept song is in it.
    static func withoutDisliked(_ entries: [QueueEntry], keep keepIndex: Int?,
                                disliked: Set<String>) -> ([QueueEntry], Int) {
        guard !disliked.isEmpty else { return (entries, keepIndex ?? 0) }
        var out: [QueueEntry] = []
        var newIndex = 0
        for (i, e) in entries.enumerated() {
            if i == keepIndex { newIndex = out.count; out.append(e); continue }
            if let v = e.videoId, disliked.contains(v) || e.like == .dislike { continue }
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
        let (list, at) = Self.withoutDisliked(q.items, keep: keepIndex, disliked: disliked)
        guard isRadio && curate, list.indices.contains(at) else { return (list, at) }
        let head = Array(list[...at])
        return (head + QueueCurator.arrange(pending: Array(list[(at + 1)...]), fixed: head), at)
    }

    /// Adds rows to the end. In a radio (when `curate` is on) the cleanup runs over
    /// everything still to come, so uploads stay behind the official songs that arrive
    /// later; songs the listener added stay where they are, right after the current one.
    mutating func appendUpcoming(_ rows: [QueueEntry], disliked: Set<String>, curate: Bool) {
        let fresh = Self.withoutDisliked(rows, keep: nil, disliked: disliked).0
        guard isRadio && curate, items.indices.contains(index) else {
            items.append(contentsOf: fresh)
            return
        }
        let end = addedEnd
        let head = Array(items[..<end])
        let pending = Array(items[end...]) + fresh
        items = head + QueueCurator.arrange(pending: pending, fixed: head)
    }
}
