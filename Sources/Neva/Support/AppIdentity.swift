import Foundation
import AppKit

/// The app's identity on macOS: preferences, caches and the sign-in cookies are kept
/// under it.
/// The bundle id is the one from the app's former name (YT Music), kept so settings,
/// sign-in and listening history stay where they are.
enum AppIdentity {
    static let bundleID = Bundle.main.bundleIdentifier ?? "io.github.demir1283.ytmusic"
    /// The app's name, everywhere it shows: "Neva", with a capital N (it was "neva", all
    /// lower case, in 3.5). File names that updaters look for stay as they were (neva.dmg).
    static let name = "Neva"
}

/// The app was called "YT Music" until 3.5, and "neva" (lower case) in 3.5: a copy still
/// named "YT Music.app" or "neva.app" (installed before, or put in place by an older
/// version's updater, which keeps the name it knows) renames itself to Neva.app next to
/// where it is and opens again from there. Not from a disk image or a quarantined download
/// (macOS runs those from a read-only place), and not when a Neva.app is already there.
enum AppRename {
    static let oldName = "YT Music.app"
    static let oldNames = [oldName, "neva.app"]

    @MainActor
    static func renameIfNeeded() -> Bool {
        let current = Bundle.main.bundleURL
        let path = current.path
        guard !path.hasPrefix("/Volumes/"), !path.contains("/AppTranslocation/") else { return false }
        let dir = current.deletingLastPathComponent()
        let fm = FileManager.default
        // The name as it is on disk: on the Mac's usual (case-insensitive) disk the path
        // the app was opened by can be spelled differently.
        let given = current.lastPathComponent
        let onDisk = (try? fm.contentsOfDirectory(atPath: dir.path))?
            .first { $0.caseInsensitiveCompare(given) == .orderedSame } ?? given
        let targetName = "\(AppIdentity.name).app"
        guard onDisk != targetName, oldNames.contains(onDisk) else { return false }
        let target = dir.appendingPathComponent(targetName)
        // Only the letter case changes (neva.app → Neva.app): the same folder, renamed in place.
        let caseOnly = onDisk.caseInsensitiveCompare(targetName) == .orderedSame
        guard caseOnly || !fm.fileExists(atPath: target.path) else { return false }
        guard rename(dir.appendingPathComponent(onDisk).path, target.path) == 0 else {
            let reason = String(cString: strerror(errno))
            EngineLog.write("Ad değişikliği yapılamadı (\(onDisk) → \(targetName)): \(reason)")
            return false
        }
        EngineLog.write("Uygulama yeni adıyla açılıyor: \(target.path)")
        M.relaunch(at: target.path)
        return true
    }
}

/// One Neva at a time. Opened while another copy of it already runs (the same app from
/// another folder: one in Applications and a build next to the project, say), macOS starts
/// a second one with its own window. Instead, the running one comes forward with its
/// window, and this one quits before showing anything or loading anything.
/// The app's own relaunches (an update, the rename) wait for the old one to quit first.
enum SingleInstance {
    @MainActor
    static func handOffIfRunning() {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleID)
                .first(where: { $0.processIdentifier != me && !$0.isTerminated }),
              let url = other.bundleURL else { return }
        NSLog("neva: already running at %@, handing over to it", url.path)
        // Opening the running copy again brings it forward and shows its window, even when
        // it was closed (hidden) to keep the music playing (applicationShouldHandleReopen).
        let done = DispatchSemaphore(value: 0)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 3)
        exit(0)
    }
}
