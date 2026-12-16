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
///     Link by a launcher:    POST /v1/account/device-link {proof, client, title_id, platform,
///                                                         machine_id, language} -> {code, poll, expires_in}
///                            POST /v1/account/device-link/poll {poll}          -> {state}
///                            POST /v1/account/device-link/poll {poll, proof, client}
///                                                                              -> {state: linked, ...session}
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
        /// The account's id on the server (`account_id`): how the hand-over and other programs tell
        /// accounts apart, since a gamertag can change.
        var accountId: Int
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

    // MARK: Linking by a launcher's approval

    /// The answer to asking for a device link: the code the player types in a launcher that is signed
    /// in to their account, and the secret this device polls with (never shown).
    struct DeviceLinkAnswer: Decodable, Equatable, Sendable {
        var code: String
        var poll: String
        /// Seconds the code lasts (two minutes).
        var expiresIn: Int
    }

    /// Where a device link stands, as the poll answers it.
    enum DeviceLinkState: String, Decodable, Equatable, Sendable {
        /// Nobody has answered the code yet.
        case pending
        /// The player refused this device in the launcher (told once).
        case refused
        /// The code ran out, was used up, or the secret is unknown: a new code is needed.
        case expired
        /// The player allowed this device: the poll with a fresh proof of the key now links it.
        case approved
        /// Only in the answer to the poll with a proof: the key is linked and signed in.
        case linked
    }

    /// What the poll with a proof gives: the session, or the state the link is in instead.
    enum FinishedDeviceLink: Equatable, Sendable {
        case linked(SessionAnswer)
        case notLinked(DeviceLinkState)
    }

    private struct DeviceLinkRequest: Encodable {
        var publicKey: String
        var challenge: String
        var signature: String
        var client: String
        var titleId: String
        var platform: String
        var machineId: String
        var language: String
    }

    /// Asks the server for a device link for `key`, which the player then approves in a launcher.
    func requestDeviceLink(key: DeviceKey, client: String, machineID: String, language: String) async throws(APIError) -> DeviceLinkAnswer {
        let proof = try await proof(of: key, client: client)
        let body = DeviceLinkRequest(publicKey: proof.publicKey, challenge: proof.challenge, signature: proof.signature,
                                     client: client, titleId: Self.appTitleID, platform: Self.platformName,
                                     machineId: machineID, language: language)
        return try await post("/v1/account/device-link", body: body)
    }

    private struct DeviceLinkPoll: Encodable { var poll: String }
    private struct DeviceLinkPollAnswer: Decodable { var state: DeviceLinkState }

    /// Where the link of the secret `poll` stands. Sends no proof, so it never links the key.
    func pollDeviceLink(poll: String) async throws(APIError) -> DeviceLinkState {
        let answer: DeviceLinkPollAnswer = try await post("/v1/account/device-link/poll", body: DeviceLinkPoll(poll: poll))
        return answer.state
    }

    private struct DeviceLinkFinish: Encodable {
        var poll: String
        var publicKey: String
        var challenge: String
        var signature: String
        var client: String
    }

    /// The poll's answer with a proof: `{state}`, plus the session's fields when it is `linked`.
    private struct DeviceLinkFinishAnswer: Decodable {
        var finished: FinishedDeviceLink

        private enum CodingKeys: String, CodingKey { case state }

        init(from decoder: Decoder) throws {
            let state = try decoder.container(keyedBy: CodingKeys.self).decode(DeviceLinkState.self, forKey: .state)
            finished = state == .linked ? .linked(try SessionAnswer(from: decoder)) : .notLinked(state)
        }
    }

    /// Once the link is approved: proves this device still holds `key` (the one that asked), which
    /// links the key to the approving account and signs it in. Another key's proof answers `expired`.
    func finishDeviceLink(poll: String, key: DeviceKey, client: String) async throws(APIError) -> FinishedDeviceLink {
        let proof = try await proof(of: key, client: client)
        let body = DeviceLinkFinish(poll: poll, publicKey: proof.publicKey, challenge: proof.challenge,
                                    signature: proof.signature, client: client)
        let answer: DeviceLinkFinishAnswer = try await post("/v1/account/device-link/poll", body: body)
        return answer.finished
    }
}
