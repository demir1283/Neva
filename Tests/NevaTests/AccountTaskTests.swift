import Foundation
import XCTest
@testable import Neva

@MainActor
final class AccountTaskTests: XCTestCase {
    private final class Source: LibrarySource {
        var loggedIn = true
        var epoch = 0
        var requests: [String] = []
        var beforeReply: (() -> Void)?
        var account: AccountTask { AccountTask { [self] in epoch } }
        func refreshLikedIndex() async {}
        func releaseScriptMemory() {}

        func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T {
            requests.append(name)
            let callback = beforeReply
            beforeReply = nil
            callback?()
            let reply = name == "searchSuggestions" ? #"{"suggestions":[],"items":[]}"# : #""playlist""#
            return try JSONDecoder().decode(type, from: Data(reply.utf8))
        }
    }

    func testSwitchBeforePlaylistTaskStartsEvenWhenReturningToFirstAccount() async {
        let source = Source()
        let library = LibraryStore()
        library.source = source
        let delayed = source.account.start { _ in
            _ = try? await library.createPlaylist(title: "Test", description: "", privacy: .PRIVATE)
        }
        source.epoch += 2
        await delayed.value
        XCTAssertTrue(source.requests.isEmpty)
        XCTAssertEqual(library.playlistRevision, 0)
    }

    func testLatePlaylistReplyCannotRefreshNewLibrary() async {
        let source = Source()
        let library = LibraryStore()
        library.source = source
        source.beforeReply = { library.clear() }
        do {
            _ = try await library.createPlaylist(title: "Test", description: "", privacy: .PRIVATE)
            XCTFail("Stale response accepted")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected cancellation")
        }
        XCTAssertEqual(library.playlistRevision, 0)
        XCTAssertEqual(source.requests, ["createPlaylist"])
    }

    func testNestedTasksKeepOriginalAccount() async {
        let source = Source()
        let task = source.account.start { account in
            XCTAssertTrue(account.isCurrent)
            source.epoch += 1
            XCTAssertFalse(account.isCurrent)
            let child = source.account.start { _ in XCTFail("Old child adopted the new account") }
            await child.value
        }
        await task.value
        XCTAssertTrue(source.account.isCurrent)
        XCTAssertNil(AccountTask.origin)
    }

    func testOldSuggestionsDoNotEnterNewCache() async throws {
        let source = Source()
        let catalog = CatalogStore(source: source)
        source.beforeReply = { catalog.clear() }
        do {
            _ = try await catalog.searchSuggestions("same")
            XCTFail("Stale search result")
        } catch is CancellationError {}
        _ = try await catalog.searchSuggestions("same")
        _ = try await catalog.searchSuggestions("same")
        XCTAssertEqual(source.requests, ["searchSuggestions", "searchSuggestions"])
    }
}
