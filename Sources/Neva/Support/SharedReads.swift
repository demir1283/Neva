import Foundation

/// Only simultaneous reads share a result. Each caller can leave independently.
/// A forced refresh moves existing waiters to the new read, so an older reply
/// cannot replace the refreshed page.
@MainActor
final class SharedReads<Key: Hashable & Sendable, Value: Sendable> {
    private final class Read {
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
    }

    private var running: [Key: Read] = [:]

    func value(for key: Key, force: Bool = false,
               _ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        let value: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let current = running[key], !force {
                    current.waiters[id] = continuation
                    return
                }
                let read = Read()
                if let previous = running[key] {
                    previous.task?.cancel()
                    read.waiters = previous.waiters
                    previous.waiters = [:]
                }
                read.waiters[id] = continuation
                running[key] = read
                read.task = Task { [weak read] in
                    guard !Task.isCancelled else { return }
                    let result: Result<Value, Error>
                    do { result = .success(try await work()) }
                    catch { result = .failure(error) }
                    guard let read, running[key] === read else { return }
                    running[key] = nil
                    for waiter in read.waiters.values { waiter.resume(with: result) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id, for: key) }
        }
        try Task.checkCancellation()
        return value
    }

    private func cancel(_ id: UUID, for key: Key) {
        guard let read = running[key], let waiter = read.waiters.removeValue(forKey: id) else { return }
        if read.waiters.isEmpty {
            running[key] = nil
            read.task?.cancel()
        }
        waiter.resume(throwing: CancellationError())
    }

    func cancelAll() {
        for read in running.values {
            read.task?.cancel()
            for waiter in read.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
        running.removeAll()
    }
}
