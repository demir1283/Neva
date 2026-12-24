import Foundation

struct HomeLoadKey: Equatable {
    let session, refresh, listens: Int
    let chip: FilterChip?

    init?(session: Int, chip: FilterChip?, refresh: Int, listens: Int,
          visible: Bool, atHome: Bool) {
        guard session > 0, visible, atHome else { return nil }
        self.session = session
        self.chip = chip
        self.refresh = refresh
        self.listens = listens
    }
}

/// Owns the jobs awaited more than once or with a deadline during a single build.
@MainActor
final class HomeBuildTasks {
    private var stops: [() -> Void] = []
    private var cancelled = false

    static func run<T: Sendable>(_ work: @MainActor (HomeBuildTasks) async throws -> T) async throws -> T {
        let jobs = HomeBuildTasks()
        defer { jobs.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await work(jobs)
        } onCancel: {
            Task { @MainActor in jobs.cancel() }
        }
    }

    func start<T: Sendable>(_ work: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let task = Task { @MainActor in await work() }
        if cancelled || Task.isCancelled { task.cancel() }
        else { stops.append { task.cancel() } }
        return task
    }

    private func cancel() {
        cancelled = true
        for stop in stops { stop() }
        stops.removeAll()
    }
}
