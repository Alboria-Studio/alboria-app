import CryptoKit
import Foundation
import IOKit

/// The App's device key: the Ed25519 key that signs this install in to Alboria, as Azura's launcher
/// and the Sera hub sign theirs (alboria-server src/auth.ts).
///
/// The server knows a device only by its public key. An emailed code links the key to an account
/// once (`POST /v1/account/verify`); from then on every sign-in is the key's signature of a fresh
/// challenge (`/v1/auth/challenge`, then `/v1/auth/session`). Only the 32-byte seed is secret, and it
/// is kept in the Keychain (KeychainStore), never in a file.
struct DeviceKey: Sendable {
    /// What the server puts before a challenge when it checks the signature (auth.ts `AUTH_CONTEXT`).
    static let authContext = Data("alboria-auth-v1".utf8)

    private let privateKey: Curve25519.Signing.PrivateKey

    /// A new random key.
    init() {
        privateKey = Curve25519.Signing.PrivateKey()
    }

    /// The key of a known 32-byte seed.
    init(seed: Data) throws {
        privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    /// The 32-byte seed (RFC 8032's private key), the only secret.
    var seed: Data { privateKey.rawRepresentation }

    /// The 32-byte public key in standard base64, as the server reads `public_key`.
    var publicKeyBase64: String { privateKey.publicKey.rawRepresentation.base64EncodedString() }

    /// The signature the server checks at sign-in: of the context, then the challenge's bytes.
    func signChallenge(_ challenge: Data) throws -> Data {
        try privateKey.signature(for: Self.authContext + challenge)
    }
}

/// The computer's ID as the server receives it (`machine_id`): never the ID itself, only a hash, the
/// same one Azura's launcher and the Sera hub send, so the server sees one computer whichever
/// program links it.
enum MachineID {
    /// What the hash covers before the ID (the launcher's `MACHINE_CONTEXT`).
    static let context = Data("alboria-machine-v1".utf8)

    /// The ID macOS keeps for this computer (the platform expert's IOPlatformUUID, which
    /// `ioreg -rd1 -c IOPlatformExpertDevice` prints), or nil when it cannot be read.
    static func rawID() -> String? {
        let expert = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard expert != 0 else { return nil }
        defer { IOObjectRelease(expert) }
        let value = IORegistryEntryCreateCFProperty(expert, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)
        guard let id = value?.takeRetainedValue() as? String, !id.isEmpty else { return nil }
        return id
    }

    /// Base64 of SHA-256 of the context, a zero byte, then `raw` trimmed and in lowercase.
    static func hash(of raw: String) -> String {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digest = SHA256.hash(data: context + Data([0]) + Data(id.utf8))
        return Data(digest).base64EncodedString()
    }

    /// This computer's hash. When macOS gives no ID, the device key's public key stands in, so the
    /// server still gets a stable value for this install.
    static func hash(fallbackKey: String) -> String {
        hash(of: rawID() ?? "alboria-app-key:\(fallbackKey)")
    }
}
