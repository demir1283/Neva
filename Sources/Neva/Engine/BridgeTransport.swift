import Foundation

/// Typed commands for services sharing the current session.
@MainActor
protocol CommandSource: AnyObject {
    func call<T: Decodable>(_ name: String, _ args: [String: Any], as type: T.Type) async throws -> T
}

/// The data script seen from Swift: one of its commands, called by name with its arguments
/// as JSON, answers with JSON. `NativeCore` runs the real script in JavaScriptCore; tests
/// give the engine's callers (`StreamResolver`, for one) a stand-in that answers canned
/// JSON, with no script and no network.
protocol BridgeTransport: Sendable {
    /// `priority`: which line the command's requests wait in (RequestGate).
    func call(_ name: String, argsJSON: String, priority: RequestGate.Priority) async throws -> String
}

extension BridgeTransport {
    func call(_ name: String, argsJSON: String) async throws -> String {
        try await call(name, argsJSON: argsJSON, priority: .high)
    }

    /// A command's answer, decoded. The arguments are made into JSON by the caller, on its
    /// own side, so nothing but a string crosses over.
    func decoded<T: Decodable>(_ name: String, argsJSON: String, priority: RequestGate.Priority = .high,
                               as type: T.Type = T.self) async throws -> T {
        let json = try await call(name, argsJSON: argsJSON, priority: priority)
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}

/// Arguments for a bridge command, as the JSON string `BridgeTransport.call` takes.
func bridgeArguments(_ args: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
}
