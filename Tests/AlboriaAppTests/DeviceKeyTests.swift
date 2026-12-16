import CryptoKit
import XCTest
@testable import AlboriaApp

/// The device key signs as Azura's launcher and game do, and the computer's ID is hashed as they do.
final class DeviceKeyTests: XCTestCase {
    /// The seed 0, 1, …, 31: its public key with standard Ed25519 (RFC 8032), the vector the launcher
    /// tests against too.
    private let seed = Data(0..<32)

    func testSeedGivesTheLaunchersPublicKey() throws {
        let key = try DeviceKey(seed: seed)
        XCTAssertEqual(key.publicKeyBase64, "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=")
        XCTAssertEqual(key.seed, seed)
    }

    func testSignsTheContextThenTheChallenge() throws {
        let key = try DeviceKey(seed: seed)
        let challenge = Data(repeating: 7, count: 32)
        let signature = try key.signChallenge(challenge)
        XCTAssertEqual(signature.count, 64)
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: key.publicKeyBase64)!)
        XCTAssertTrue(publicKey.isValidSignature(signature, for: Data("alboria-auth-v1".utf8) + challenge))
        XCTAssertFalse(publicKey.isValidSignature(signature, for: challenge), "the context is part of what is signed")
    }

    func testNewKeysAreDifferent() {
        XCTAssertNotEqual(DeviceKey().publicKeyBase64, DeviceKey().publicKeyBase64)
    }

    func testRefusesASeedOfTheWrongLength() {
        XCTAssertThrowsError(try DeviceKey(seed: Data(repeating: 1, count: 31)))
    }

    func testHashesTheComputersIDWithTheAlboriaPrefix() {
        // SHA-256("alboria-machine-v1" 0x00 "abc-123"), whatever the case or spaces around the ID.
        let expected = Data(SHA256.hash(data: Data("alboria-machine-v1\0abc-123".utf8))).base64EncodedString()
        XCTAssertEqual(MachineID.hash(of: "abc-123"), expected)
        XCTAssertEqual(MachineID.hash(of: " ABC-123\n"), expected)
        XCTAssertEqual(Data(base64Encoded: MachineID.hash(fallbackKey: "key"))?.count, 32)
    }

    func testReadsThisMacsID() {
        XCTAssertNotNil(MachineID.rawID())
    }
}
