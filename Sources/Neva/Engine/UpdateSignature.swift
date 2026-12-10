import CryptoKit
import Foundation

/// Proof that a downloaded update was made by this project.
///
/// The release workflow signs each disk image with the project's Ed25519 key (kept only in
/// the repository's secrets and the maintainer's Keychain; see Tools/update-key.swift) and
/// attaches the signature as "<image>.sig". Before the updater puts a downloaded app in
/// place of this one, the image must match its signature under the public key below. A
/// changed image, a missing signature or a signature by any other key stops the update,
/// and this copy keeps running.
enum UpdateSignature {
    /// The public half of the project's signing key (base64, 32 bytes). Not a secret.
    static let publicKey = "X3r/JqXPrK7MTaAPojjBbB0Q8QmsG1XRDZilWy6/dxI="

    static var isConfigured: Bool { key(publicKey) != nil }

    /// Whether `signature` (base64, as in the .sig file) signs `data` under `publicKey`.
    static func isValid(_ data: Data, signature: String, publicKey: String = UpdateSignature.publicKey) -> Bool {
        guard let key = key(publicKey),
              let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
              sig.count == 64 else { return false }
        return key.isValidSignature(sig, for: data)
    }

    static func key(_ base64: String) -> Curve25519.Signing.PublicKey? {
        guard let raw = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)),
              raw.count == 32 else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }
}
