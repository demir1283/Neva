import Foundation
// JSValue and JSContext predate Sendable; they are only ever used on `queue` here.
@preconcurrency import JavaScriptCore
import CryptoKit
import WebKit

/// Where the script engine is made. JavaScriptCore ties its own timers (memory clean-up) to
/// the run loop of the thread its engine was made on, and each of them first waits for the
/// script to pause. Made on the main thread, they held up drawing and scrolling whenever the
/// script was reading a long answer; here nobody waits for them.
private final class ScriptThread: @unchecked Sendable {
    static let shared = ScriptThread()
    /// Set once, before `init` returns.
    private var loop: CFRunLoop?

    private init() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            loop = CFRunLoopGetCurrent()
            RunLoop.current.add(NSMachPort(), forMode: .default)   // keeps the loop running
            ready.signal()
            while true {
                autoreleasepool { _ = RunLoop.current.run(mode: .default, before: .distantFuture) }
            }
        }
        thread.name = "ytmusic.script.timers"
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
    }

    private final class Made: @unchecked Sendable { var context: JSContext? }

    func context() -> JSContext? {
        guard let loop else { return nil }
        let made = Made()
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            made.context = JSContext()
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        done.wait()
        return made.context
    }
}

/// Runs the YouTube Music data layer without a web page.
///
/// The same script the hidden web player used (`BridgeScript.source`) is evaluated in a
/// bare JavaScriptCore context; its HTTP requests are carried out here with URLSession,
/// using the signed-in cookies. No WebKit page (and none of its memory) is involved.
///
/// The script runs on its own serial queue, never on the main thread: reading YouTube's
/// answers (up to 3 MB of JSON each, a dozen at once at launch) would otherwise hold up
/// drawing and scrolling. Everything that touches the context goes through `queue`.
final class NativeCore: BridgeTransport, @unchecked Sendable {
    private let ctx: JSContext
    private let session: URLSession
    private let queue = DispatchQueue(label: "ytmusic.script", qos: .userInitiated)
    /// The priority of what the script is running right now (RequestGate). Only read and
    /// written on `queue`. The script runs only when a command starts or one of its requests
    /// answers, and each time all of what follows belongs to that command; so it is set
    /// there, and every request made meanwhile waits in that command's line. Nothing of it
    /// goes to YouTube.
    private var priority: RequestGate.Priority = .high

    // Confined to the script queue, like the JS promises they complete.
    private final class Command: @unchecked Sendable {
        // Only the script queue reads or changes this flag.
        var cancelled = false
    }
    private var command = Command()
    private var requests: [UUID: (command: Command, task: Task<Void, Never>)] = [:]
    private var invalidated = false

    func invalidate() {
        session.invalidateAndCancel()
        queue.async { [self] in
            invalidated = true
            for request in requests.values { request.task.cancel() }
            requests.removeAll()
        }
    }

    init?() {
        guard let c = ScriptThread.shared.context() else { return nil }
        ctx = c
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 25
        session = URLSession(configuration: cfg)
        // Loaded on the script's queue: the main thread doesn't wait. Every later use of the
        // context goes through the same queue, so it always comes after this.
        queue.async { [self] in install() }
    }

    private func install() {
        ctx.exceptionHandler = { _, error in
            NSLog("neva JS: %@", error?.toString() ?? "?")
        }
        let session = self.session
        let queue = self.queue
        let userAgent = YTAuth.userAgent
        let http: @convention(block) (String, String, String, String, String, JSValue, JSValue) -> Void = {
            [weak self] url, method, headersJSON, body, auth, resolve, reject in
            // Only YouTube's and Google's sites, and 1001Tracklists (set lists), over HTTPS.
            guard let u = URL(string: url), YTAuth.isAllowedBridgeURL(u) else {
                EngineLog.write("İzin verilmeyen adres reddedildi: \(URL(string: url)?.host ?? "?")")
                reject.call(withArguments: [M.t("Geçersiz adres", "Invalid address")])
                return
            }
            var req = URLRequest(url: u)
            req.httpMethod = method
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(YTAuth.acceptLanguage, forHTTPHeaderField: "Accept-Language")
            if let d = headersJSON.data(using: .utf8),
               let h = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] {
                for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
            }
            // The account's signature goes to YouTube only.
            if !auth.isEmpty, let host = u.host, YTAuth.isYouTubeAuthHost(host),
               let a = YTAuth.authorization(origin: auth) {
                req.setValue(a, forHTTPHeaderField: "Authorization")
            }
            if !body.isEmpty { req.httpBody = Data(body.utf8) }
            // Through the gate: a few at a time per host, busy answers to reads retried
            // (RequestGate). The waiting happens there, not on this queue.
            let request = req
            guard let core = self, !core.invalidated else {
                reject.call(withArguments: ["Cancelled"])
                return
            }
            let priority = core.priority
            let command = core.command
            guard !command.cancelled else {
                reject.call(withArguments: ["Cancelled"])
                return
            }
            // The account's cookies only for YouTube's and Google's sites; another site's
            // requests go without them, and what it sets is kept in memory only.
            let via = YTAuth.isGoogleHost(u.host ?? "") ? session : NoCacheSession.shared
            let id = UUID()
            let task = Task.detached {
                let (data, status, error) = await RequestGate.shared.send(request, with: via, priority: priority)
                let text = String(decoding: data ?? Data(), as: UTF8.self)
                let message = error?.localizedDescription
                queue.async {
                    // What runs now continues the command that made this request.
                    core.requests[id] = nil
                    core.priority = priority
                    core.command = command
                    if core.invalidated || command.cancelled {
                        reject.call(withArguments: ["Cancelled"])
                    } else if let message {
                        reject.call(withArguments: [message])
                    } else {
                        resolve.call(withArguments: [status, text])
                    }
                }
            }
            core.requests[id] = (command, task)
        }
        ctx.setObject(unsafeBitCast(http, to: AnyObject.self), forKeyedSubscript: "__nativeHttp" as NSString)
        ctx.evaluateScript(BridgeScript.nativePrelude)
        ctx.evaluateScript(BridgeScript.source)
    }

    /// Frees what the script engine no longer needs (after loading many pages at once).
    func collectGarbage() {
        queue.async { [ctx] in
            JSGarbageCollect(ctx.jsGlobalContextRef)
            // Freed blocks otherwise stay counted against the app (≈ 40 MB after start-up).
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// Calls one of the script's commands and returns its JSON result. Its requests wait in
    /// `priority`'s line (RequestGate).
    func call(_ name: String, argsJSON: String, priority: RequestGate.Priority) async throws -> String {
        try Task.checkCancellation()
        let command = Command()
        // Once issued, writes need a definitive answer even if their view goes away.
        let reads = Self.cancellableReads
        guard reads.contains(name) else {
            return try await invoke(name, argsJSON: argsJSON, priority: priority, command: command)
        }
        return try await readCommand(name, argsJSON: argsJSON, priority: priority, command: command)
    }

    private static let cancellableReads: Set<String> = ["browse", "browseIn", "home", "search", "searchMore", "searchSuggestions",
                                  "libraryPage", "more", "categoryCovers", "channelPhotos", "playlistIndex",
                                  "ytHome", "ytSearch", "ytRelated", "tracklist", "lyrics", "queueMore", "videoDurations"]

    private func readCommand(_ name: String, argsJSON: String, priority: RequestGate.Priority, command: Command) async throws -> String {
        return try await withTaskCancellationHandler {
            let value = try await invoke(name, argsJSON: argsJSON, priority: priority, command: command)
            try Task.checkCancellation()
            return value
        } onCancel: {
            self.queue.async {
                command.cancelled = true
                for request in self.requests.values where request.command === command {
                    request.task.cancel()
                }
            }
        }
    }

    private func invoke(_ name: String, argsJSON: String, priority: RequestGate.Priority, command: Command) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            queue.async { [self, ctx] in
                self.command = command
                guard !invalidated, !command.cancelled else { cont.resume(throwing: CancellationError()); return }
                self.priority = priority
                guard let api = ctx.objectForKeyedSubscript("__ytmusic"), !api.isUndefined,
                      let promise = api.invokeMethod("call", withArguments: [name, argsJSON]),
                      !promise.isUndefined, !promise.isNull else {
                    cont.resume(throwing: EngineError.notReady)
                    return
                }
                let ok: @convention(block) (JSValue) -> Void = { value in
                    cont.resume(returning: value.toString() ?? "null")
                }
                let fail: @convention(block) (JSValue) -> Void = { error in
                    guard !command.cancelled else { cont.resume(throwing: CancellationError()); return }
                    var message = error.toString() ?? M.t("Bilinmeyen hata", "Unknown error")
                    if error.isObject, let m = error.objectForKeyedSubscript("message"), m.isString {
                        message = m.toString() ?? message
                    }
                    cont.resume(throwing: EngineError.js(message))
                }
                promise.invokeMethod("then", withArguments: [
                    unsafeBitCast(ok, to: AnyObject.self),
                    unsafeBitCast(fail, to: AnyObject.self),
                ])
            }
        }
    }

    /// Plain GET with the account cookies (used once at start to read the page's config).
    func fetchText(_ url: URL) async throws -> String {
        guard YTAuth.isAllowedBridgeURL(url) else { throw URLError(.unsupportedURL) }
        var req = URLRequest(url: url)
        req.setValue(YTAuth.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(YTAuth.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        let (data, _) = try await session.data(for: req)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Sign-in cookies and the request signature YouTube's web clients use.
enum YTAuth {
    static let origin = "https://music.youtube.com"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"

    static var acceptLanguage: String {
        let langs = Locale.preferredLanguages.prefix(2)
        return langs.isEmpty ? "en-US" : langs.joined(separator: ",")
    }

    private static func jar() -> [String: String] {
        var out: [String: String] = [:]
        for c in HTTPCookieStorage.shared.cookies(for: URL(string: origin + "/")!) ?? [] {
            out[c.name] = c.value
        }
        return out
    }

    static var hasAuthCookies: Bool {
        let j = jar()
        return j["SAPISID"] != nil || j["__Secure-3PAPISID"] != nil
    }

    /// The `Authorization` value: a hash of the time, a cookie and the origin.
    static func authorization(origin: String = origin) -> String? {
        let j = jar()
        let ts = Int(Date().timeIntervalSince1970)
        func hash(_ secret: String) -> String {
            Insecure.SHA1.hash(data: Data("\(ts) \(secret) \(origin)".utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        var parts: [String] = []
        if let s = j["SAPISID"] ?? j["__Secure-3PAPISID"] { parts.append("SAPISIDHASH \(ts)_\(hash(s))") }
        if let s = j["__Secure-1PAPISID"] { parts.append("SAPISID1PHASH \(ts)_\(hash(s))") }
        if let s = j["__Secure-3PAPISID"] { parts.append("SAPISID3PHASH \(ts)_\(hash(s))") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func isAccountCookie(_ c: HTTPCookie) -> Bool {
        isGoogleHost(c.domain)
    }

    // MARK: Which sites (the bridge's requests, the account's cookies, the sign-in sheet)

    /// youtube.com or google.com, or a site under them ("music.youtube.com"). A cookie's
    /// domain may start with a dot (".youtube.com").
    static func isGoogleHost(_ host: String) -> Bool {
        let h = bare(host)
        return ["youtube.com", "google.com"].contains { h == $0 || h.hasSuffix("." + $0) }
    }

    /// Where the account's signature (`authorization`) may go: YouTube's sites.
    static func isYouTubeAuthHost(_ host: String) -> Bool {
        let h = bare(host)
        return h == "youtube.com" || h.hasSuffix(".youtube.com")
    }

    /// What the data script may ask for: YouTube's and Google's sites, and 1001Tracklists
    /// (set lists), over HTTPS.
    static func isAllowedBridgeURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host else { return false }
        let h = bare(host)
        return isGoogleHost(h) || h == "www.1001tracklists.com" || h == "1001tracklists.com"
    }

    /// Where the sign-in sheet may go: any HTTPS page (a company's own sign-in included)
    /// and WebKit's own blank pages; no files, data, scripts or other apps' links.
    static func isAllowedLoginURL(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return true
        case "about": return ["about:blank", "about:srcdoc"].contains(url.absoluteString.lowercased())
        default: return false
        }
    }

    private static func bare(_ host: String) -> String {
        var h = host.lowercased()
        while h.hasPrefix(".") { h.removeFirst() }
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// Copies the sign-in cookies from the sign-in sheet's store (WebKit) to the app's own.
    /// Without `force` this only happens when the app has no session of its own yet.
    @MainActor
    static func syncCookies(force: Bool) async {
        if !force && hasAuthCookies { return }
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        // The session may have ended while WebKit was reading the previous account.
        guard !Task.isCancelled else { return }
        let storage = HTTPCookieStorage.shared
        if force { clearCookies() }
        for c in cookies where isAccountCookie(c) { storage.setCookie(c) }
    }

    static func clearCookies() {
        let storage = HTTPCookieStorage.shared
        for c in storage.cookies ?? [] where isAccountCookie(c) { storage.deleteCookie(c) }
    }
}

/// One URLSession for small one-off requests (lyrics, player script): never caches.
enum NoCacheSession {
    static let shared: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 30
        return URLSession(configuration: cfg)
    }()
}

/// Removes everything earlier versions stored and turns off system caches.
enum StorageCleanup {
    @MainActor
    static func run() {
        // No HTTP cache anywhere (memory or disk).
        URLCache.shared.removeAllCachedResponses()
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        let fm = FileManager.default
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? fm.removeItem(at: caches.appendingPathComponent("YT Music"))
            // Everything in the app's cache folder goes, except the saved stream solver.
            let own = caches.appendingPathComponent(AppIdentity.bundleID)
            for item in (try? fm.contentsOfDirectory(at: own, includingPropertiesForKeys: nil)) ?? []
            where item.lastPathComponent != SigSolver.solverDir.lastPathComponent {
                try? fm.removeItem(at: item)
            }
        }
        // Old diagnostics logs next to the app: under the app's former name always, under
        // its name when the log is off.
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        for old in ["YT Music.log", "YT Music (önceki).log"] {
            try? fm.removeItem(at: folder.appendingPathComponent(old))
        }
        if !UserDefaults.standard.bool(forKey: "diagnosticLog") {
            try? fm.removeItem(at: folder.appendingPathComponent("Neva.log"))
        }
        // The big saved queue of earlier versions.
        UserDefaults.standard.removeObject(forKey: "lastSession")
        // Cookies other sites (1001Tracklists) set in the account's store before 3.7: their
        // requests now go without it. Done once.
        if !UserDefaults.standard.bool(forKey: "cleanedOtherCookies") {
            let storage = HTTPCookieStorage.shared
            for c in storage.cookies ?? [] where !YTAuth.isGoogleHost(c.domain) { storage.deleteCookie(c) }
            UserDefaults.standard.set(true, forKey: "cleanedOtherCookies")
        }
        // Web data left by the old hidden web player / sign-in page: keep only cookies
        // (the sign-in). Done once.
        if !UserDefaults.standard.bool(forKey: "cleanedWebData2") {
            let store = WKWebsiteDataStore.default()
            var types = WKWebsiteDataStore.allWebsiteDataTypes()
            types.remove(WKWebsiteDataTypeCookies)
            store.removeData(ofTypes: types, modifiedSince: .distantPast) {
                UserDefaults.standard.set(true, forKey: "cleanedWebData2")
            }
        }
    }

    /// After signing in: the sign-in page's cache and storage go, cookies stay.
    @MainActor
    static func clearWebCaches() {
        var types = WKWebsiteDataStore.allWebsiteDataTypes()
        types.remove(WKWebsiteDataTypeCookies)
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {}
    }
}
