import Foundation
import XCTest
@testable import Neva

final class RetiredRecordsTests: XCTestCase {
    func testOnlyTheListeningRecordsAreRemoved() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(suite)
        let account = base.appendingPathComponent("accounts/abc")
        try files.createDirectory(at: account, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: base)
        }
        let records = [base, account].map { $0.appendingPathComponent("listening.jsonl") }
        let kept = account.appendingPathComponent("content-preferences.sqlite")
        for file in records + [kept] { try Data([1]).write(to: file) }
        defaults.set(false, forKey: "listeningHistory")
        defaults.set(true, forKey: "account.abc.listeningHistory")
        defaults.set(["a"], forKey: "account.abc.inboxSeen")

        for _ in 0..<2 {
            RetiredRecords.remove(base: base, defaults: defaults)
            XCTAssertFalse(records.contains { files.fileExists(atPath: $0.path) })
            XCTAssertTrue(files.fileExists(atPath: kept.path))
            XCTAssertNil(defaults.object(forKey: "listeningHistory"))
            XCTAssertNil(defaults.object(forKey: "account.abc.listeningHistory"))
            XCTAssertEqual(defaults.stringArray(forKey: "account.abc.inboxSeen"), ["a"])
        }
    }
}
