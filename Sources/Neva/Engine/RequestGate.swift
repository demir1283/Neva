import Foundation

/// Every request the data script makes goes through here: at most a few at a time per
/// host, and a short, polite retry when YouTube says it is busy.
///
/// - The home page and New Releases fan out to dozens of requests at once (artist pages,
///   channel photos, the playlist index). Six at a time per host keeps them from arriving
///   as one burst, which YouTube answers with 429 ("Resource has been exhausted").
/// - A 429 or 503 is retried twice at most, after the time YouTube asks for (Retry-After)
///   or else after 1 s and then 2 s, with a little jitter. Only reads are retried: a
///   request that changes something (a like, a playlist edit, a subscription) is never sent
///   twice on its own.
///
/// - Requests wait in two lines per host: `high` (playing, the home page's own rows, the
///   bell, opening a page or a search, anything that changes something) goes before
///   `normal` (background work that asks for many pages at once: channel photos, the
///   playlist index, library pages, category covers…). After four `high` in a row one
///   `normal` goes, so background work is never held back for good.
///
/// Waiting happens here, in Swift, never on the script's queue or the main thread.
actor RequestGate {
    static let shared = RequestGate(perHost: 6)

    /// Which line a request waits in.
    enum Priority: Sendable, Equatable {
        case high, normal

        /// Commands of the data script that ask for many pages in the background: they
        /// wait behind what the listener is waiting for. Everything else is `high`.
        static let backgroundCommands: Set<String> = [
            "channelPhotos", "playlistIndex", "libraryPage", "more", "categoryCovers", "ytRelated", "ytSearch", "videoDurations",
        ]

        static func of(command name: String) -> Priority {
            backgroundCommands.contains(name) ? .normal : .high
        }

        /// Set around work that should run in the background whatever commands it uses
        /// (the home page's secondary rows): every command called inside it is `normal`.
        @TaskLocal static var forced: Priority?
    }

    /// The two lines of one host. After `highRun` high requests in a row, a waiting normal
    /// one goes first.
    struct WaitList<Element> {
        private(set) var high: [Element] = []
        private(set) var normal: [Element] = []
        private var servedHigh = 0
        let highRun: Int

        init(highRun: Int = 4) { self.highRun = highRun }

        var isEmpty: Bool { high.isEmpty && normal.isEmpty }
        var count: Int { high.count + normal.count }

        mutating func push(_ e: Element, _ priority: Priority) {
            if priority == .high { high.append(e) } else { normal.append(e) }
        }

        mutating func remove(where matches: (Element) -> Bool) -> Element? {
            if let i = high.firstIndex(where: matches) { return high.remove(at: i) }
            if let i = normal.firstIndex(where: matches) { return normal.remove(at: i) }
            return nil
        }

        mutating func pop() -> Element? {
            if !high.isEmpty, normal.isEmpty || servedHigh < highRun {
                servedHigh += 1
                return high.removeFirst()
            }
            if !normal.isEmpty {
                servedHigh = 0
                return normal.removeFirst()
            }
            return nil
        }
    }

    private let perHost: Int
    private var active: [String: Int] = [:]
    private struct Waiter {
        let id: UUID
        let result: CheckedContinuation<Bool, Never>
    }
    private var waiting: [String: WaitList<Waiter>] = [:]

    init(perHost: Int) {
        self.perHost = perHost
    }

    /// A place for one request to `host`: at once while there is room, otherwise in line.
    @discardableResult
    func acquire(_ host: String, _ priority: Priority) async -> Bool {
        guard !Task.isCancelled else { return false }
        if active[host, default: 0] < perHost {
            active[host, default: 0] += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation {
                waiting[host, default: WaitList()].push(Waiter(id: id, result: $0), priority)
            }
        } onCancel: {
            Task { await self.cancel(host, id) }
        }
    }

    private func cancel(_ host: String, _ id: UUID) {
        guard let waiter = waiting[host]?.remove(where: { $0.id == id }) else { return }
        if waiting[host]?.isEmpty == true { waiting[host] = nil }
        waiter.result.resume(returning: false)
    }

    /// The place goes straight to the next in line (high first), if any.
    func release(_ host: String) {
        if var line = waiting[host], let next = line.pop() {
            waiting[host] = line.isEmpty ? nil : line
            next.result.resume(returning: true)
        } else {
            active[host, default: 1] -= 1
            if active[host] == 0 { active[host] = nil }
        }
    }

    /// Requests waiting for a place at `host` (for tests).
    func waitingCount(_ host: String) -> Int { waiting[host]?.count ?? 0 }

    /// Sends the request when its host has room; retries a busy answer to a read.
    /// Returns the body, the HTTP status (0 when there was none) and the error, if any.
    func send(_ request: URLRequest, with session: URLSession,
              priority: Priority = .high) async -> (data: Data?, status: Int, error: Error?) {
        let host = request.url?.host ?? ""
        let retryable = Self.isRead(request)
        var attempt = 0
        while true {
            let asked = Date()
            guard await acquire(host, priority) else { return (nil, 0, CancellationError()) }
            if Task.isCancelled {
                release(host)
                return (nil, 0, CancellationError())
            }
            // Diagnostics: a request that waited long for a place, or took long, is logged
            // (a slow answer holds one of the host's six places).
            let waited = Date().timeIntervalSince(asked)
            if waited > 3 {
                EngineLog.write("İstek sırası: \(host)\(request.url?.path ?? "") \(String(format: "%.1f", waited)) sn yer bekledi")
            }
            let started = Date()
            var data: Data?
            var response: URLResponse?
            var failure: Error?
            do {
                let (body, answer) = try await session.data(for: request)
                data = body
                response = answer
            } catch {
                failure = error
            }
            release(host)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let took = Date().timeIntervalSince(started)
            if took > 8 {
                EngineLog.write("Yavaş istek: \(host)\(request.url?.path ?? "") \(String(format: "%.1f", took)) sn, "
                                + (failure.map { "hata: \($0.localizedDescription)" } ?? "durum \(status)"))
            }
            if retryable, attempt < 2, status == 429 || status == 503,
               let wait = Self.delay(attempt: attempt, retryAfter: http?.value(forHTTPHeaderField: "Retry-After")) {
                EngineLog.write("İstek yoğun (\(status)) \(host)\(request.url?.path ?? ""): \(String(format: "%.1f", wait)) sn sonra yeniden")
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                attempt += 1
                continue
            }
            return (data, status, failure)
        }
    }

    /// Reads that may be sent again: any GET, and YouTube's read endpoints.
    nonisolated static func isRead(_ request: URLRequest) -> Bool {
        if (request.httpMethod ?? "GET").uppercased() == "GET" { return true }
        let last = request.url?.lastPathComponent ?? ""
        return ["browse", "search", "next", "player", "get_notification_menu", "get_search_suggestions",
                "account_menu", "resolve_url", "get_add_to_playlist"].contains(last)
    }

    /// How long to wait before attempt `attempt + 1`: what YouTube asked for (in seconds),
    /// else 1 s, 2 s… with up to a quarter more at random. Nil when the wait asked for is
    /// longer than 10 s: better to give up and let the page show what it has.
    nonisolated static func delay(attempt: Int, retryAfter: String?, jitter: Double = Double.random(in: 0...0.25)) -> Double? {
        if let value = retryAfter?.trimmingCharacters(in: .whitespaces), let seconds = Double(value) {
            return seconds <= 10 ? max(0, seconds) : nil
        }
        let base = Double(1 << attempt)
        return base * (1 + jitter)
    }
}
