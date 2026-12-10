import Foundation

/// One piece of work per key at a time: whoever asks for a key while its work runs waits
/// for that work (once) instead of starting it again. Nothing is kept once it is done:
/// keeping results is the caller's business.
@MainActor
final class InFlight<Value: Sendable> {
    private var running: [String: (id: UUID, task: Task<Value, Never>)] = [:]

    /// Keys whose work is running now.
    var count: Int { running.count }

    func run(_ key: String, _ work: @escaping @MainActor () async -> Value) async -> Value {
        if let current = running[key] { return await current.task.value }
        let id = UUID()
        let task = Task { @MainActor in await work() }
        running[key] = (id, task)
        let value = await task.value
        // Only this run's entry: one started after `cancelAll` stays.
        if running[key]?.id == id { running[key] = nil }
        return value
    }

    /// Stops what is running (the account changed, say); those waiting get what it has.
    func cancelAll() {
        for current in running.values { current.task.cancel() }
        running = [:]
    }
}
