import Foundation

/// The app's identity on macOS: preferences, caches and the sign-in cookies are kept
/// under it.
/// The bundle id is the one from the app's former name (YT Music), kept so settings,
/// sign-in and listening history stay where they are.
enum AppIdentity {
    static let bundleID = Bundle.main.bundleIdentifier ?? "io.github.demir1283.ytmusic"
    /// The app's name, everywhere: always lower case.
    static let name = "neva"
}

/// The app was called "YT Music" until 3.5: a copy still named "YT Music.app" (installed
/// before, or put in place by an older version's updater, whose disk image keeps that
/// name) renames itself to neva.app next to where it is and opens again from there.
/// Not from a disk image or a quarantined download (macOS runs those from a read-only
/// place), and not when a neva.app is already there.
enum AppRename {
    static let oldName = "YT Music.app"

    @MainActor
    static func renameIfNeeded() -> Bool {
        let current = Bundle.main.bundleURL
        guard current.lastPathComponent == oldName else { return false }
        let path = current.path
        guard !path.hasPrefix("/Volumes/"), !path.contains("/AppTranslocation/") else { return false }
        let target = current.deletingLastPathComponent().appendingPathComponent("\(AppIdentity.name).app")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path) else { return false }
        do {
            try fm.moveItem(at: current, to: target)
        } catch {
            EngineLog.write("Ad değişikliği yapılamadı (\(oldName) → \(target.lastPathComponent)): \(error.localizedDescription)")
            return false
        }
        EngineLog.write("Uygulama yeni adıyla açılıyor: \(target.path)")
        M.relaunch(at: target.path)
        return true
    }
}
