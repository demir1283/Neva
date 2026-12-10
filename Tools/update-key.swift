// Neva's update signing key (Ed25519). Run from the project folder:
//
//   swift Tools/update-key.swift new | gh secret set NEVA_UPDATE_KEY -R demir1283/Neva
//       Makes a new key once. The private half is saved in your login Keychain ("Neva
//       update signing key") and written to the pipe, straight into the repository's
//       secrets; it is never shown on screen (without a pipe the command refuses). The
//       public half is shown: it goes into Sources/Neva/Engine/UpdateSignature.swift.
//   swift Tools/update-key.swift public
//       The public half of the key: from $NEVA_UPDATE_KEY when set, else from the Keychain.
//   swift Tools/update-key.swift sign FILE
//       A signature (base64) for FILE, with the key from $NEVA_UPDATE_KEY (the release
//       workflow) or else from the Keychain.
//
// The private key is never written to a file, the repository or a log.
import CryptoKit
import Foundation
import Security

let service = "Neva update signing key"
let account = "Neva"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func keychainKey() -> Data? {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
    return item as? Data
}

func signingKey() -> Curve25519.Signing.PrivateKey {
    let raw: Data
    if let env = ProcessInfo.processInfo.environment["NEVA_UPDATE_KEY"], !env.isEmpty {
        guard let data = Data(base64Encoded: env.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            fail("NEVA_UPDATE_KEY is not base64.")
        }
        raw = data
    } else if let data = keychainKey() {
        raw = data
    } else {
        fail("No signing key: NEVA_UPDATE_KEY is empty and the Keychain has none (run `new` once).")
    }
    guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("The signing key is not an Ed25519 private key.")
    }
    return key
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "new":
    guard isatty(STDOUT_FILENO) == 0 else {
        fail("Refusing to print a private key on screen. Pipe it into the secret:\n"
            + "  swift Tools/update-key.swift new | gh secret set NEVA_UPDATE_KEY -R demir1283/Neva")
    }
    guard keychainKey() == nil else {
        fail("The Keychain already has \"\(service)\"; not replacing it (every installed copy "
            + "trusts that key). `public` shows its public half.")
    }
    let key = Curve25519.Signing.PrivateKey()
    let add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrLabel as String: service,
        kSecValueData as String: key.rawRepresentation,
    ]
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { fail("Couldn't save the key in the Keychain (\(status)).") }
    FileHandle.standardError.write(Data("""
        Saved in your login Keychain as "\(service)".
        Public key (safe to share; goes into UpdateSignature.swift):
        \(key.publicKey.rawRepresentation.base64EncodedString())

        """.utf8))
    FileHandle.standardOutput.write(Data(key.rawRepresentation.base64EncodedString().utf8))
case "public":
    print(signingKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard args.count == 2 else { fail("usage: swift Tools/update-key.swift sign FILE") }
    let url = URL(fileURLWithPath: args[1])
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { fail("Can't read \(args[1]).") }
    let key = signingKey()
    guard let signature = try? key.signature(for: data),
          key.publicKey.isValidSignature(signature, for: data) else { fail("Signing \(args[1]) failed.") }
    print(signature.base64EncodedString())
default:
    fail("usage: swift Tools/update-key.swift new | public | sign FILE")
}
