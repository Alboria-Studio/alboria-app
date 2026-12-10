import Foundation

/// The account requests of the Alboria API, as alboria-server defines them (src/api.ts and
/// src/accountApi.ts). An account has no password: a 6-digit code emailed to it proves it is the
/// player's, and each device then signs in with its own key.
///
///     Sign in, every start:  POST /v1/auth/challenge {public_key}              -> {challenge}
///                            POST /v1/auth/session   {proof, client}           -> the session
///     Link the key, once:    POST /v1/account/code   {purpose, email, gamertag?, language, machine_id}
///                            POST /v1/account/verify {proof, client, purpose, email, code, gamertag?,
///                                                     language, title_id, platform, machine_id}
///                                                                              -> the session
///     Sign out:              POST /v1/account/devices/remove {public_key}  (signed in)
///
/// The proof is the public key, a fresh challenge (good for 60 seconds, once) and the key's
/// signature of it. A session's token lasts `expires_in` seconds (an hour) and lives only in the
/// server's memory: there is no refresh request, the key simply signs in again.
extension APIClient {
    /// The title ID the App links its device with (auth.ts `APP_TITLE_ID`).
    static let appTitleID = "A1B0A990"
    /// What the server calls this system in the account's device list and sign-in emails.
    static let platformName = "Mac"

    /// Why a code is asked for: a new account (with its gamertag), or an account that exists.
    enum CodePurpose: String, Codable, Sendable {
        case create
        case signIn = "signin"
    }

    /// The answer to a request that signs in (`/v1/auth/session` and `/v1/account/verify`).
    struct SessionAnswer: Decodable, Equatable, Sendable {
        var token: String
        /// Seconds the token lasts from the answer.
        var expiresIn: Int?
        var gamertag: String
        var tag: Int
        /// False for an account made while the server sent no codes; nil from older servers (verified).
        var emailVerified: Bool?
        /// When an unverified account must prove its email by (ISO 8601).
        var verifyBy: String?
        var tester: Bool?
        /// Why a moderator asks for a new gamertag; nil when nobody does.
        var renameRequired: String?
    }

    /// The answer to asking for a code.
    struct CodeAnswer: Decodable, Equatable, Sendable {
        /// Seconds the code lasts.
        var expiresIn: Int?
        /// Seconds before another code can be asked for.
        var resendIn: Int?
        /// False while the server sends no codes: an account is then made without one, unverified.
        var codeNeeded: Bool?
        /// A development server's code, given in its answer (ALBORIA_DEV_CODES); nil otherwise.
        var devCode: String?
    }

    private struct ChallengeRequest: Encodable { var publicKey: String }
    private struct ChallengeAnswer: Decodable { var challenge: String }

    /// The proof that this program holds `key`, with the client string every proof carries.
    struct Proof: Encodable, Sendable {
        var publicKey: String
        var challenge: String
        var signature: String
        var client: String
    }

    /// Asks for a challenge and signs it: the proof that a signing-in request carries.
    func proof(of key: DeviceKey, client: String) async throws(APIError) -> Proof {
        let answer: ChallengeAnswer = try await post("/v1/auth/challenge", body: ChallengeRequest(publicKey: key.publicKeyBase64))
        guard let challenge = Data(base64Encoded: answer.challenge), !challenge.isEmpty else {
            throw APIError.badAnswer("The server's answer has no challenge")
        }
        do {
            return Proof(publicKey: key.publicKeyBase64, challenge: answer.challenge,
                         signature: try key.signChallenge(challenge).base64EncodedString(), client: client)
        } catch {
            throw APIError.badAnswer("The challenge could not be signed: \(error)")
        }
    }

    /// Signs a linked key in. No gamertag is sent, as the Sera hub does: the server answers with the
    /// account's own, so nothing kept on this Mac ever renames the account.
    func signIn(key: DeviceKey, client: String) async throws(APIError) -> SessionAnswer {
        try await post("/v1/auth/session", body: try await proof(of: key, client: client))
    }

    private struct CodeRequest: Encodable {
        var purpose: CodePurpose
        var email: String
        var gamertag: String?
        var language: String
        var machineId: String
    }

    /// Asks the server to email a code: `gamertag` only for `create`.
    func requestCode(purpose: CodePurpose, email: String, gamertag: String?, language: String,
                     machineID: String) async throws(APIError) -> CodeAnswer {
        try await post("/v1/account/code", body: CodeRequest(purpose: purpose, email: email,
                                                              gamertag: purpose == .create ? gamertag : nil,
                                                              language: language, machineId: machineID))
    }

    private struct VerifyRequest: Encodable {
        var publicKey: String
        var challenge: String
        var signature: String
        var client: String
        var purpose: CodePurpose
        var email: String
        var code: String?
        var gamertag: String?
        var language: String
        var titleId: String
        var platform: String
        var machineId: String
    }

    /// Links `key` with the emailed code (to a new account or to the email's) and signs it in. With
    /// codes off on the server, `code` is nil and `gamertag` makes the account.
    func verify(key: DeviceKey, client: String, purpose: CodePurpose, email: String, code: String?,
                gamertag: String?, language: String, machineID: String) async throws(APIError) -> SessionAnswer {
        let proof = try await proof(of: key, client: client)
        let body = VerifyRequest(publicKey: proof.publicKey, challenge: proof.challenge, signature: proof.signature,
                                 client: client, purpose: purpose, email: email, code: code,
                                 gamertag: purpose == .create ? gamertag : nil, language: language,
                                 titleId: Self.appTitleID, platform: Self.platformName, machineId: machineID)
        return try await post("/v1/account/verify", body: body)
    }

    private struct RemoveDeviceRequest: Encodable { var publicKey: String }

    /// Unlinks the device `publicKey` from the signed-in account; for this device's own key, that
    /// signs it out on the server too.
    func removeDevice(publicKey: String, token: String) async throws(APIError) {
        let _: EmptyAnswer = try await post("/v1/account/devices/remove", body: RemoveDeviceRequest(publicKey: publicKey), token: token)
    }
}
