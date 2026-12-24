import Foundation

/// Files earlier versions kept that nothing reads any more.
enum RetiredRecords {
    /// The listening record (3.0–3.6), every account's and the one from before accounts, and
    /// its switch. The disliked and hidden content beside it isn't touched.
    static func remove(base: URL = ContentPreferenceStore.baseDirectory, defaults: UserDefaults = .standard) {
        let files = FileManager.default
        let accounts = base.appendingPathComponent("accounts", isDirectory: true)
        let folders = (try? files.contentsOfDirectory(at: accounts, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for folder in [base] + folders {
            let record = folder.appendingPathComponent("listening.jsonl")
            guard files.fileExists(atPath: record.path) else { continue }
            do {
                try files.removeItem(at: record)
                removed += 1
            } catch {
                EngineLog.write("Eski dinleme kaydı silinemedi: \(error.localizedDescription)")
            }
        }
        if removed > 0 { EngineLog.write("Eski dinleme kaydı silindi (\(removed) dosya)") }
        for key in defaults.dictionaryRepresentation().keys
        where key == "listeningHistory" || (key.hasPrefix("account.") && key.hasSuffix(".listeningHistory")) {
            defaults.removeObject(forKey: key)
        }
    }
}
