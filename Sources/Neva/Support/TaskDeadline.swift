import Foundation
import os

extension Task where Failure == Never {
    /// The task's value if it is done within `seconds`; nil otherwise, or at once when the
    /// one waiting is cancelled. The task itself goes on either way (its value can still be
    /// awaited later).
    func value(within seconds: Double) async -> Success? {
        let race = Race<Success>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (answer: CheckedContinuation<Success?, Never>) in
                race.begin(answer) {
                    [
                        Task<Void, Never> { race.finish(await self.value) },
                        Task<Void, Never> {
                            try? await Task<Never, Never>.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                            race.finish(nil)
                        },
                    ]
                }
            }
        } onCancel: {
            race.finish(nil)
        }
    }
}

/// The first of a value, the deadline and a cancellation answers; the timer is stopped then
/// (waiting for the value can't be: it ends when the task does).
private final class Race<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var answer: CheckedContinuation<Value?, Never>?
        var helpers: [Task<Void, Never>] = []
        var over = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func begin(_ answer: CheckedContinuation<Value?, Never>, start: () -> [Task<Void, Never>]) {
        let early = state.withLock { s -> Bool in
            if s.over { return true }
            s.answer = answer
            return false
        }
        // Cancelled before it began.
        if early { answer.resume(returning: nil); return }
        let helpers = start()
        let late = state.withLock { s -> Bool in
            if s.over { return true }
            s.helpers = helpers
            return false
        }
        if late { helpers.forEach { $0.cancel() } }
    }

    func finish(_ value: Value?) {
        let (answer, helpers) = state.withLock { s -> (CheckedContinuation<Value?, Never>?, [Task<Void, Never>]) in
            let taken = (s.answer, s.helpers)
            s.answer = nil
            s.helpers = []
            s.over = true
            return taken
        }
        helpers.forEach { $0.cancel() }
        answer?.resume(returning: value)
    }
}
