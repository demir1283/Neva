import Foundation

/// Capture the account at the action site, before the task can be scheduled.
/// Child commands inherit the original epoch even if they start much later.
@MainActor
struct AccountTask {
    @TaskLocal static var origin: Int?
    private let epoch: Int
    private let current: @MainActor () -> Int

    init(_ current: @escaping @MainActor () -> Int) {
        self.current = current
        epoch = Self.origin ?? current()
    }

    var isCurrent: Bool { !Task.isCancelled && epoch == current() }

    @discardableResult
    func start(_ work: @escaping @MainActor (AccountTask) async -> Void) -> Task<Void, Never> {
        Task {
            guard isCurrent else { return }
            await Self.$origin.withValue(epoch) { await work(self) }
        }
    }
}
