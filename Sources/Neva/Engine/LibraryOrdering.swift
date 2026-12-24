import Foundation

extension LibrarySort {
    private func precedes(_ a: MediaItem, _ b: MediaItem) -> Bool {
        a.title.localizedStandardCompare(b.title) == (self == .az ? .orderedAscending : .orderedDescending)
    }

    func apply(_ items: [MediaItem]) -> [MediaItem] {
        self == .recent ? items : items.sorted(by: precedes)
    }

    /// The existing prefix wins ties, just as in a stable sort of all pages.
    func merging(_ page: [MediaItem], into prefix: [MediaItem]) -> [MediaItem] {
        guard self != .recent else { return prefix + page }
        let next = apply(page)
        guard let first = next.first, let last = prefix.last, precedes(first, last) else {
            return prefix + next
        }
        var result: [MediaItem] = []
        result.reserveCapacity(prefix.count + next.count)
        var i = 0, j = 0
        while i < prefix.count && j < next.count {
            if precedes(next[j], prefix[i]) {
                result.append(next[j])
                j += 1
            } else {
                result.append(prefix[i])
                i += 1
            }
        }
        result.append(contentsOf: prefix[i...])
        result.append(contentsOf: next[j...])
        return result
    }

    /// A locally added item used to be prepended before stable sorting.
    func insertionIndex(for item: MediaItem, in items: [MediaItem]) -> Int {
        guard self != .recent else { return 0 }
        var low = 0, high = items.count
        while low < high {
            let mid = low + (high - low) / 2
            if precedes(items[mid], item) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Runs on the generic executor. Compare all metadata before notifying SwiftUI.
    func changes(from current: [MediaItem], page: [MediaItem]?, append: Bool) async -> [MediaItem]? {
        guard !Task.isCancelled else { return nil }
        let result = append ? merging(page ?? [], into: current) : apply(page ?? current)
        return result == current ? nil : result
    }
}
