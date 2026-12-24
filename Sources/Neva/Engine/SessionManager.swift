import Foundation
import Observation
import WebKit

enum WebSheetKind: String, Identifiable {
    /// Google sign-in: the only web page the app ever shows, and only while signing in.
    case login
    var id: String { rawValue }
}

/// Restore account preferences before releasing commands to the new session.
@MainActor
protocol SessionDelegate: AnyObject {
    func restorePreferences(for scope: AccountScope) async throws
    func sessionDidReset(signingOut: Bool)
    func sessionDidStart(started: ContinuousClock.Instant)
}

protocol SessionBridge: BridgeTransport {
    func invalidate()
    func collectGarbage()
    func fetchText(_ url: URL) async throws -> String
}

extension NativeCore: SessionBridge {}

/// Owns the authenticated bridge and its lifetime. A reconnect keeps the account
/// epoch, while sign-in and sign-out invalidate all outstanding account commands.
@MainActor @Observable
final class SessionManager: PlaybackSource {
    @ObservationIgnored weak var delegate: (any SessionDelegate)?

    static let homeURL = URL(string: "https://music.youtube.com/")!
    static let loginURL = URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F")!
    static let userAgent = YTAuth.userAgent

    @ObservationIgnored private var core: (any SessionBridge)?

    init(core: (any SessionBridge)? = nil) {
        self.core = core
    }

    private(set) var accountEpoch = 0
    private(set) var scope: AccountScope = .pending
    private var checkingIdentity = false
    @ObservationIgnored private var bootTask: Task<Void, Never>?
    @ObservationIgnored private var clearingCookies = false
    @ObservationIgnored private var loginRequested = false

    @ObservationIgnored private var visitorData: String?
    @ObservationIgnored private var playerJS: URL?
    @ObservationIgnored private var playerSts: Int?

    // Connection
    private(set) var booted = false
    private(set) var loggedIn = false
    /// Zero during account changes. Published after bootstrap and account lookup,
    /// so the library can load in parallel with the first visible pages.
    @ObservationIgnored private var sessionSerial = 0
    private(set) var sessionID = 0
    private(set) var loadError: String?
    private(set) var account: AccountInfo?
    /// The Google sign-in sheet.
    var webSheet: WebSheetKind?

    private func resetAccount(signingOut: Bool) {
        accountEpoch += 1
        scope = .pending
        checkingIdentity = false
        bootTask?.cancel()
        bootTask = nil
        loadError = nil
        loggedIn = false
        booted = false
        account = nil
        visitorData = nil
        playerJS = nil
        playerSts = nil
        core?.invalidate()
        core = nil
        sessionID = 0
        delegate?.sessionDidReset(signingOut: signingOut)
    }

    // MARK: - Start-up

    /// `syncFromSignIn`: copy the cookies of a sign-in that just happened in the sheet.
    private func boot(syncFromSignIn: Bool) async {
        let epoch = accountEpoch
        defer {
            if epoch == accountEpoch {
                bootTask = nil
                checkingIdentity = false
            }
        }
        loadError = nil
        if !booted { EngineLog.reset() }
        EngineLog.write("Başlangıç: istek")
        // Each stage's time since the start, in the log (Açılış: …).
        let started = ContinuousClock.now
        if core == nil { core = NativeCore() }
        guard let core else {
            loadError = M.t("JavaScript motoru başlatılamadı.", "The JavaScript engine couldn't start.")
            return
        }

        // Only touches WebKit's cookie store right after signing in (or for a first
        // migration); normally the app's own cookie storage is used.
        await YTAuth.syncCookies(force: syncFromSignIn)
        guard epoch == accountEpoch else { return }
        EngineLog.write("Açılış: çerezler \(EngineLog.ms(since: started))")
        let html: String
        do {
            html = try await core.fetchText(Self.homeURL)
            guard epoch == accountEpoch else { return }
            EngineLog.write("Açılış: YouTube Music sayfası \(EngineLog.ms(since: started))")
        } catch {
            guard epoch == accountEpoch else { return }
            EngineLog.write("Başlangıç: ana sayfa alınamadı — \(error.localizedDescription)")
            loadError = error.localizedDescription
            return
        }
        let args: [String: Any] = [
            "html": html,
            "hasAuth": YTAuth.hasAuthCookies,
            "lang": M.language.rawValue,
            "region": Locale.current.region?.identifier ?? "US",
            // YouTube's own texts (row titles, "Videos", dates) in the app's language, so the
            // two never mix (a Turkish Mac with an English YouTube account, say).
            "forceLang": M.language.rawValue,
            "ui": M.language.rawValue,
            "phrases": M.translations?.bridge ?? [:],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: args),
              let json = try? await core.call("bootstrap", argsJSON: String(decoding: data, as: UTF8.self)),
              let info = try? JSONDecoder().decode(BootInfo.self, from: Data(json.utf8)) else {
            guard epoch == accountEpoch else { return }
            // Bootstrap may already have changed the script's account configuration.
            if booted { resetAccount(signingOut: false) }
            EngineLog.write("Başlangıç: yapılandırma okunamadı")
            loadError = M.t("YouTube Music yapılandırması okunamadı.", "YouTube Music's configuration couldn't be read.")
            return
        }
        EngineLog.write("Açılış: yapılandırma \(EngineLog.ms(since: started))")
        guard epoch == accountEpoch else { return }
        visitorData = info.visitorData
        playerSts = info.sts
        playerJS = info.playerJs.flatMap { SigSolver.canonicalPlayerURL($0) }
        if playerJS == nil, let api = try? await core.fetchText(URL(string: "https://www.youtube.com/iframe_api")!),
           let r = api.range(of: #"player\\?/[0-9a-fA-F]{8}\\?/"#, options: .regularExpression) {
            guard epoch == accountEpoch else { return }
            let id = api[r].filter { $0.isHexDigit }.suffix(8)
            playerJS = URL(string: "https://www.youtube.com/s/player/\(id)/player_ias.vflset/en_US/base.js")
        }
        EngineLog.write("Başlangıç: giriş=\(info.loggedIn) yapılandırma=\(info.parsed) kanal hesabı=\(info.channelAccount.map { $0 ? "var" : "yok" } ?? "?") oynatıcı=\(playerJS.map { SigSolver.playerID($0) } ?? "yok")")
        guard epoch == accountEpoch else { return }
        if let playerJS {
            // Get the stream solver ready before the first song is played.
            Task.detached(priority: .utility) {
                do { try await SigSolver.shared.prepare(playerURL: playerJS) }
                catch { EngineLog.write("Çözücü hazırlanamadı: \(error.localizedDescription)") }
            }
        }
        await resolveIdentity(loggedIn: info.loggedIn, epoch: epoch, started: started)
    }

    /// Resolve the active channel after bootstrap, before releasing waiting commands.
    func resolveIdentity(loggedIn signedIn: Bool, epoch: Int, started: ContinuousClock.Instant) async {
        guard epoch == accountEpoch, let core else { return }
        checkingIdentity = true
        let current: AccountInfo?
        if signedIn {
            current = try? await core.decoded("account", argsJSON: "{}", as: AccountInfo?.self)
            guard epoch == accountEpoch else { return }
            EngineLog.write("Açılış: hesap \(EngineLog.ms(since: started))")
        } else {
            current = nil
        }
        let next = AccountScope(loggedIn: signedIn, handle: current?.handle)
        if booted, signedIn, current == nil {
            resetAccount(signingOut: false)
            loadError = M.t("Hesap doğrulanamadı. Yeniden dene.", "Couldn't verify the account. Try again.")
            return
        }
        // A reconnect may have picked up another channel. Keep the newly
        // bootstrapped bridge but invalidate work belonging to the old one.
        if scope != .pending && (scope != next || next == .unidentified) {
            accountEpoch += 1
            bootTask = nil
            sessionID = 0
            delegate?.sessionDidReset(signingOut: false)
        }
        let restoreEpoch = accountEpoch
        do {
            try await delegate?.restorePreferences(for: next)
        } catch {
            guard restoreEpoch == accountEpoch else { return }
            resetAccount(signingOut: false)
            loadError = M.t("İçerik tercihleri açılamadı. Yeniden dene.", "Couldn’t open content preferences. Try again.")
            return
        }
        guard restoreEpoch == accountEpoch else { return }
        scope = next
        account = current
        loggedIn = signedIn
        booted = true
        checkingIdentity = false
        sessionSerial += 1
        sessionID = sessionSerial
        delegate?.sessionDidStart(started: started)
        EngineLog.write("Açılış: oturum hazır \(EngineLog.ms(since: started))")
    }

    private func start(syncFromSignIn: Bool) {
        guard bootTask == nil, !clearingCookies else { return }
        checkingIdentity = true
        loadError = nil
        bootTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.boot(syncFromSignIn: syncFromSignIn)
        }
    }

    private func wait(timeout: TimeInterval = 30, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { throw EngineError.notReady }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: - Commands

    func call<T: Decodable>(_ name: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let epoch = AccountTask.origin ?? accountEpoch
        guard epoch == accountEpoch else { throw CancellationError() }
        let argsJSON = try bridgeArguments(args)
        try await wait {
            epoch != self.accountEpoch || (!self.checkingIdentity && (self.booted || self.loadError != nil))
        }
        try Task.checkCancellation()
        guard epoch == accountEpoch else { throw CancellationError() }
        guard loadError == nil, booted else { throw EngineError.notReady }
        guard let core else { throw EngineError.notReady }
        do {
            // Background commands (and anything run inside `Priority.$forced` set to
            // `.normal`) wait behind what the listener is waiting for (RequestGate).
            let priority = RequestGate.Priority.forced ?? .of(command: name)
            let result = try await core.decoded(name, argsJSON: argsJSON, priority: priority, as: T.self)
            if checkingIdentity {
                try await wait { !self.checkingIdentity || epoch != self.accountEpoch }
            }
            try Task.checkCancellation()
            guard epoch == accountEpoch, loadError == nil else { throw CancellationError() }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard epoch == accountEpoch else { throw CancellationError() }
            EngineLog.write("Veri hatası (\(name)): \(error.localizedDescription)")
            throw error
        }
    }

    /// Lets the script engine free the pages it has read (LibraryStore, while indexing).
    func releaseScriptMemory() {
        core?.collectGarbage()
    }

    /// What playback needs for the account's own stream (PlaybackSource).
    var streamRoute: StreamRoute {
        StreamRoute(bridge: core, playerJS: playerJS, sts: playerSts, visitorData: visitorData)
    }

    // MARK: - Account

    func showLogin() {
        // Do not open a new sign-in page while WebKit is deleting the old cookies.
        if clearingCookies { loginRequested = true; return }
        webSheet = .login
    }

    func loginFinished() {
        guard webSheet == .login else { return }
        webSheet = nil
        resetAccount(signingOut: false)
        let epoch = accountEpoch
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard self?.accountEpoch == epoch else { return }
            StorageCleanup.clearWebCaches()
        }
        start(syncFromSignIn: true)
    }

    func signOut() {
        guard !clearingCookies else { return }
        clearingCookies = true
        webSheet = nil
        resetAccount(signingOut: true)
        YTAuth.clearCookies()
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { [weak self] records in
            let targets = records.filter { $0.displayName.contains("google") || $0.displayName.contains("youtube") }
            store.removeData(ofTypes: types, for: targets) { [weak self] in
                guard let self else { return }
                self.clearingCookies = false
                self.reloadHome()
                if self.loginRequested {
                    self.loginRequested = false
                    self.showLogin()
                }
            }
        }
    }

    func reloadHome() { start(syncFromSignIn: false) }
}
