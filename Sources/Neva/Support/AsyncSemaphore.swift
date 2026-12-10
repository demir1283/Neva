import Foundation

/// At most `count` holders at a time; the others wait their turn in order, without polling
/// (each waiter is resumed by the `signal` of one that finishes).
@MainActor
final class AsyncSemaphore {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) {
        free = count
    }

    func wait() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// The place goes straight to the longest waiter, if any.
    func signal() {
        if waiting.isEmpty {
            free += 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}
