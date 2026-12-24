/// Count- and cost-bounded cache with constant-time promotion and eviction.
/// Access is serialized by the owning store.
final class LRUCache<Value> {
    private final class Entry {
        let key: String
        var value: Value
        var cost = 0
        weak var older: Entry?
        var newer: Entry?

        init(_ key: String, _ value: Value) {
            self.key = key
            self.value = value
        }
    }

    private let limit: Int
    private let costLimit: Int
    private(set) var totalCost = 0
    private var entries: [String: Entry] = [:]
    private var oldest: Entry?
    private var newest: Entry?

    init(limit: Int, costLimit: Int = .max) {
        precondition(limit > 0 && costLimit > 0)
        self.costLimit = costLimit
        self.limit = limit
    }

    var count: Int { entries.count }

    func value(for key: String) -> Value? {
        guard let entry = entries[key] else { return nil }
        promote(entry)
        return entry.value
    }

    func insert(_ value: Value, for key: String, cost: Int = 0) {
        guard cost >= 0, cost <= costLimit else { return }
        let entry = entries[key] ?? Entry(key, value)
        totalCost -= entry.cost
        entry.value = value
        entry.cost = cost
        entries[key] = entry
        promote(entry)
        while totalCost > costLimit - cost { evictOldest() }
        totalCost += cost
        trim(to: limit)
    }

    private func evictOldest() {
        guard let entry = oldest else { return }
        oldest = entry.newer
        oldest?.older = nil
        if oldest == nil { newest = nil }
        totalCost -= entry.cost
        entries[entry.key] = nil
    }

    private func promote(_ entry: Entry) {
        guard entry !== newest else { return }
        if entry === oldest { oldest = entry.newer }
        entry.older?.newer = entry.newer
        entry.newer?.older = entry.older
        entry.older = newest
        entry.newer = nil
        newest?.newer = entry
        newest = entry
        if oldest == nil { oldest = entry }
    }

    func trim(to count: Int) {
        guard count > 0 else {
            oldest = nil
            newest = nil
            entries = [:]
            totalCost = 0
            return
        }
        while entries.count > count { evictOldest() }
    }
}
