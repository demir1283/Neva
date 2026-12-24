import Foundation

/// A failed stream may still have another route. Only exhausted tracks count
/// towards the limit. A new play request cancels any delayed advance.
@MainActor
final class PlaybackRecovery {
    enum Action: Equatable {
        case retry(at: Double)
        case advance
        case stop
    }

    private var consecutiveFailures = 0
    private var pending: Task<Void, Never>?

    func cancelAdvance() {
        pending?.cancel()
        pending = nil
    }

    func reset() {
        cancelAdvance()
        consecutiveFailures = 0
    }

    func action(for route: StreamStore.Recovery, position: Double, hasUpcoming: Bool) -> Action {
        switch route {
        case .resumeFile, .useAnonymous, .refreshAddress:
            return .retry(at: position.isFinite ? max(0, position) : 0)
        case .skip:
            consecutiveFailures += 1
            return consecutiveFailures < 3 && hasUpcoming ? .advance : .stop
        }
    }

    nonisolated static func isTransient(_ error: Error) -> Bool {
        // AVFoundation can wrap a URL loading failure in its own error.
        var cause = error as NSError
        for _ in 0..<4 {
            if cause.domain == NSURLErrorDomain { break }
            guard let next = cause.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
            cause = next
        }
        guard cause.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: cause.code) {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut,
             .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    /// Only foreground resolution waits for connectivity. Cancelling the owning
    /// stream task interrupts both the delay and the next attempt.
    static func resolve(_ operation: () async throws -> ResolvedStream) async throws -> ResolvedStream {
        for delay in [1, 3] {
            try Task.checkCancellation()
            do { return try await operation() }
            catch where isTransient(error) {
                try await Task.sleep(for: .seconds(delay))
            }
        }
        try Task.checkCancellation()
        return try await operation()
    }

    func scheduleAdvance(_ advance: @escaping @MainActor () -> Void) {
        cancelAdvance()
        pending = Task {
            do { try await Task.sleep(nanoseconds: 1_200_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            advance()
        }
    }
}
