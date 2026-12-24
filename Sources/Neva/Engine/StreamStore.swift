import Foundation

/// What the account's own stream needs from the engine: the data script and the player
/// script's details (found at start-up); the anonymous route needs the visitor id.
struct StreamRoute {
    let bridge: (any BridgeTransport)?
    let playerJS: URL?
    let sts: Int?
    let visitorData: String?
}

/// What playback needs from the engine.
@MainActor
protocol PlaybackSource: CommandSource {
    var loggedIn: Bool { get }
    var streamRoute: StreamRoute { get }
}

/// Resolves playback addresses and keeps fallback decisions scoped to the account.
@MainActor
final class StreamStore {
    enum Recovery: Equatable {
        case resumeFile, useAnonymous, refreshAddress, skip
    }

    private let source: any PlaybackSource
    typealias AnonymousResolver = @MainActor (String, String?) async throws -> ResolvedStream
    private let resolveAnonymous: AnonymousResolver
    private var accountEpoch = 0
    private var streams: [String: ResolvedStream] = [:]
    private struct Fetch: Sendable {
        var stream: ResolvedStream
        let address: ContinuousClock.Instant?
        var hls: ContinuousClock.Instant?
    }
    @MainActor
    private final class Flight {
        var task: Task<Void, Never>?
        var lastDeparture: UUID?
        var waiters: [UUID: CheckedContinuation<Fetch, Error>] = [:]

        func finish(_ result: Result<Fetch, Error>) {
            for waiter in waiters.values { waiter.resume(with: result) }
            waiters.removeAll()
            task = nil
        }
    }
    private var resolving: [String: Flight] = [:]
    private var currentExpiry = Date.distantFuture
    private var retriedVideo: String?
    private var currentSource = ""
    /// Videos whose signed stream failed in AVPlayer: use the anonymous route for them.
    private var unsignedOnly: Set<String> = []
    /// Videos whose playlist (`DashToHLS`) failed in AVPlayer: play their file as it is.
    private var directOnly: Set<String> = []
    /// Whether the playing song was given to AVPlayer as such a playlist.
    private var currentViaPlaylist = false

    init(source: any PlaybackSource,
         resolveAnonymous: @escaping AnonymousResolver = { try await StreamResolver.resolve(videoId: $0, visitorData: $1) }) {
        self.source = source
        self.resolveAnonymous = resolveAnonymous
    }

    func resetAccount() {
        accountEpoch += 1
        for flight in resolving.values {
            flight.task?.cancel()
            flight.finish(.failure(CancellationError()))
        }
        resolving.removeAll()
        streams = [:]
        unsignedOnly = []
        directOnly = []
        retriedVideo = nil
        currentSource = ""
        currentExpiry = .distantFuture
        currentViaPlaylist = false
        DashToHLS.shared.clear()
    }

    func beginTrack() { retriedVideo = nil }

    /// Prefetching a different song must not change recovery for the active player item.
    func willPlay(_ stream: ResolvedStream) {
        currentExpiry = stream.expires
        currentSource = stream.source
        currentViaPlaylist = stream.playlist != nil
    }

    func cached(_ videoId: String, now: Date = Date()) -> ResolvedStream? {
        guard let stream = streams[videoId], stream.expires > now else { return nil }
        return stream
    }

    func resolve(_ videoId: String, attempt: PlaybackMetrics.Attempt? = nil,
                 queue: () -> (current: String?, next: String?)) async throws -> ResolvedStream {
        let epoch = accountEpoch
        try Task.checkCancellation()
        let requested: ContinuousClock.Instant? = attempt == nil ? nil : .now
        if let requested { attempt?.mark(.stream, at: requested) }
        if let s = cached(videoId) {
            attempt?.cached = true
            attempt?.mark(.address)
            return s
        }
        let fetched = try await sharedFetch(videoId, epoch: epoch)
        try Task.checkCancellation()
        guard epoch == accountEpoch else { throw CancellationError() }
        let s = fetched.stream
        if let attempt, let since = requested {
            if let address = fetched.address { attempt.mark(.address, at: max(since, address)) }
            if let hls = fetched.hls { attempt.mark(.hls, at: max(since, hls)) }
        }
        // A skip or queue edit can happen during any of the awaits above.
        let keep = queue()
        streams = streams.filter { $0.key == keep.current || $0.key == keep.next }
        if videoId == keep.current || videoId == keep.next { streams[videoId] = s }
        return s
    }

    private func sharedFetch(_ id: String, epoch: Int) async throws -> Fetch {
        let ticket = UUID()
        let flight = resolving[id] ?? Flight()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                flight.lastDeparture = nil
                flight.waiters[ticket] = waiter
                guard flight.task == nil else { return }
                resolving[id] = flight
                flight.task = Task { [weak self, weak flight] in
                    guard let self, let flight else { return }
                    let result: Result<Fetch, Error>
                    do { result = .success(try await self.fetch(id, epoch: epoch)) }
                    catch { result = .failure(error) }
                    guard self.resolving[id] === flight else { return }
                    self.resolving[id] = nil
                    flight.finish(result)
                }
            }
        } onCancel: { [weak self, weak flight] in
            Task { @MainActor in
                guard let self, let flight, let waiter = flight.waiters.removeValue(forKey: ticket) else { return }
                waiter.resume(throwing: CancellationError())
                guard flight.waiters.isEmpty else { return }
                flight.lastDeparture = ticket
                // Selection cancels prefetch before the incoming play task joins it.
                // Allow a short handoff without delaying the new request.
                try? await Task.sleep(for: .milliseconds(15))
                guard self.resolving[id] === flight, flight.lastDeparture == ticket else { return }
                self.resolving[id] = nil
                flight.task?.cancel()
                flight.task = nil
            }
        }
    }

    private func fetch(_ videoId: String, epoch: Int) async throws -> Fetch {
        guard !Task.isCancelled, epoch == accountEpoch else { throw CancellationError() }
        var errors: [String] = []
        var result: ResolvedStream?
        // 1) The account's own stream, exactly what YouTube Music's player would play.
        let route = source.streamRoute
        if source.loggedIn, let bridge = route.bridge, !unsignedOnly.contains(videoId) {
            do {
                result = try await StreamResolver.resolveSigned(videoId: videoId, bridge: bridge,
                                                                playerJS: route.playerJS, sts: route.sts)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                errors.append(M.t("hesap akışı: \(error.localizedDescription)", "account stream: \(error.localizedDescription)"))
                EngineLog.write("Akış (hesap) \(videoId): \(error.localizedDescription)")
                // 2) A video YouTube Music doesn't play: regular YouTube, with the account.
                if !PlaybackRecovery.isTransient(error), epoch == accountEpoch {
                    do {
                        result = try await StreamResolver.resolveSigned(videoId: videoId, bridge: bridge,
                                                                        playerJS: route.playerJS, sts: route.sts, regular: true)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        errors.append("YouTube: \(error.localizedDescription)")
                        EngineLog.write("Akış (YouTube) \(videoId): \(error.localizedDescription)")
                    }
                }
            }
        }
        // 3) Anonymous app clients (128 kbps).
        guard !Task.isCancelled, epoch == accountEpoch else { throw CancellationError() }
        if result == nil {
            do {
                result = try await resolveAnonymous(videoId, route.visitorData)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if PlaybackRecovery.isTransient(error) { throw error }
                errors.append(M.t("uygulama akışı: \(error.localizedDescription)", "app stream: \(error.localizedDescription)"))
                EngineLog.write("Akış (uygulama) \(videoId): \(error.localizedDescription)")
            }
        }
        guard !Task.isCancelled, epoch == accountEpoch else { throw CancellationError() }
        guard let s = result else { throw StreamError.unplayable(errors.joined(separator: "; ")) }
        EngineLog.write("Akış \(videoId): \(s.label) [\(s.source)]")
        var fetched = Fetch(stream: s, address: EngineLog.enabled ? .now : nil)
        if !directOnly.contains(videoId) {
            fetched.stream.playlist = await DashToHLS.shared.playlist(for: s, key: videoId)
            if EngineLog.enabled, s.initRange != nil, s.indexRange != nil { fetched.hls = .now }
        }
        guard !Task.isCancelled, epoch == accountEpoch else { throw CancellationError() }
        return fetched
    }

    func recovery(for vid: String, message: String, networkFailure: Bool = false) -> Recovery {
        EngineLog.write("Çalma hatası \(vid) [\(currentSource)\(currentViaPlaylist ? ", liste" : "")]: \(message)")
        streams[vid] = nil
        // An expired address says nothing about the format or account route.
        if networkFailure, retriedVideo == vid { return .skip }
        if (networkFailure || currentExpiry <= Date()), retriedVideo != vid {
            retriedVideo = vid
            return .refreshAddress
        }
        if currentViaPlaylist, !directOnly.contains(vid) {
            // The playlist made from the file's index was refused: play the file itself,
            // from where it was.
            directOnly.insert(vid)
            return .resumeFile
        } else if currentSource == "signed", !unsignedOnly.contains(vid) {
            // The deciphered stream was refused: use the other route for this track.
            unsignedOnly.insert(vid)
            return .useAnonymous
        } else if retriedVideo != vid {
            // The address may simply have expired: ask for a fresh one once.
            retriedVideo = vid
            return .refreshAddress
        } else {
            return .skip
        }
    }
}
