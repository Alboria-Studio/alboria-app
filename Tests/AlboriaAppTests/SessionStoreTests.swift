import CryptoKit
import Synchronization
import XCTest
@testable import AlboriaApp

/// The session store's states against a stub server, with a Keychain item of the tests' own.
@MainActor
final class SessionStoreTests: XCTestCase {
    private var server: StubServer!
    private var keychain: KeychainStore!
    private var sleeps: SleepRecorder!
    private var clock: TestClock!

    override func setUp() async throws {
        server = StubServer()
        keychain = KeychainStore(service: "org.alboria.app.dev.tests: session test", account: UUID().uuidString)
        sleeps = SleepRecorder()
        clock = TestClock()
        server.on("/v1/auth/challenge", reply: .json(#"{"challenge":"\#(Data(repeating: 9, count: 32).base64EncodedString())","expires_in":60}"#))
    }

    override func tearDown() async throws {
        try? keychain.delete()
    }

    private func makeStore() -> SessionStore {
        let clock = self.clock!
        return SessionStore(api: APIClient(baseURL: server.baseURL, session: server.session()), keychain: keychain,
                            clientName: SessionStore.clientName(version: "0.1.0"), language: "es",
                            logSubsystem: "org.alboria.app.dev.tests", eventsChannel: false,
                            sleep: sleeps.sleeper, now: { clock.now })
    }

    nonisolated static func session(token: String, accountID: Int = 420, gamertag: String = "Carol", tag: Int = 42) -> StubServer.Reply {
        .json(#"{"token":"\#(token)","account_id":\#(accountID),"expires_in":3600,"gamertag":"\#(gamertag)","tag":\#(tag),"lambency":false,"tester":false,"email_verified":true,"verify_by":null,"rename_required":null,"virtual_ip":"10.0.0.2"}"#)
    }

    private func keepCredential(_ key: DeviceKey, accountID: Int? = 420, gamertag: String? = "Carol", tag: Int? = 42) throws {
        let stored = SessionStore.StoredCredential(seed: key.seed, accountId: accountID, gamertag: gamertag, tag: tag)
        try keychain.write(try JSONEncoder().encode(stored))
    }

    private func storedCredential() throws -> SessionStore.StoredCredential? {
        try keychain.read().map { try JSONDecoder().decode(SessionStore.StoredCredential.self, from: $0) }
    }

    // MARK: Starting

    func testStartsSignedOutWithoutAKey() {
        let store = makeStore()
        store.start()
        XCTAssertEqual(store.state, .signedOut)
        XCTAssertNil(store.account)
        XCTAssertTrue(server.received().isEmpty)
    }

    func testAKeptKeySignsInAtStartWithoutSendingAGamertag() async throws {
        let key = DeviceKey()
        try keepCredential(key, gamertag: "Old", tag: 1)
        server.on("/v1/auth/session", reply: Self.session(token: "t1"))
        let store = makeStore()
        store.start()
        // The name kept with the key shows until the server answers.
        XCTAssertEqual(store.account?.displayName, "Old#1")
        try await eventually("signed in") { store.state == .signedIn }

        XCTAssertEqual(store.account?.displayName, "Carol#42")
        XCTAssertEqual(try storedCredential()?.gamertag, "Carol", "the server's name is kept for the next start")
        let request = try XCTUnwrap(server.received("/v1/auth/session").first)
        XCTAssertEqual(request.body["client"], .string("alboria-app/0.1.0"))
        XCTAssertEqual(request.body["public_key"], .string(key.publicKeyBase64))
        XCTAssertNil(request.body["gamertag"])
        try assertSignatureChecks(request.body)
        // The token is renewed five minutes before its hour ends.
        XCTAssertEqual(sleeps.waits, [.seconds(3300)])
        let token = try await store.validToken()
        XCTAssertEqual(token, "t1")
    }

    func testAKeyTheServerNoLongerLinksIsForgotten() async throws {
        try keepCredential(DeviceKey())
        server.on("/v1/auth/session", reply: .json(#"{"error":"no_account","message":"Create an account or sign in to link this device"}"#, status: 403))
        let store = makeStore()
        store.start()
        try await eventually("signed out") { store.state == .signedOut }
        XCTAssertEqual(store.problem, AccountText.unlinked)
        XCTAssertNil(store.account)
        XCTAssertNil(try keychain.read())
    }

    func testABannedInstallIsRefusedAndKeepsItsKey() async throws {
        try keepCredential(DeviceKey())
        server.on("/v1/auth/session", reply: .json(#"{"error":"banned","message":"Cheating"}"#, status: 403))
        let store = makeStore()
        store.start()
        try await eventually("refused") { store.state == .refused }
        XCTAssertNotNil(store.problem)
        XCTAssertNotNil(try keychain.read())
        XCTAssertTrue(sleeps.waits.isEmpty, "a refusal is not retried by itself")
    }

    func testAnUnreachableServerIsRetriedWithBackoff() async throws {
        try keepCredential(DeviceKey())
        let attempts = Mutex(0)
        server.on("/v1/auth/session") { _ in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            return attempt <= 2 ? StubServer.Reply(status: 502, chunks: [Data("<html>down</html>".utf8)]) : Self.session(token: "t1")
        }
        sleeps.allow(2)
        let store = makeStore()
        store.start()
        try await eventually("signed in after two retries") { store.state == .signedIn }
        XCTAssertEqual(sleeps.waits, [.seconds(15), .seconds(30), .seconds(3300)])
        XCTAssertNil(store.problem)
    }

    func testTheServersRetryInIsHonoured() async throws {
        try keepCredential(DeviceKey())
        server.on("/v1/auth/challenge", reply: .json(#"{"error":"too_many_requests","message":"Try again in a minute","retry_in":60}"#, status: 429))
        let store = makeStore()
        store.start()
        try await eventually("offline") { store.state == .offline }
        try await eventually("a retry was scheduled") { !self.sleeps.waits.isEmpty }
        XCTAssertEqual(sleeps.waits, [.seconds(60)])
    }

    // MARK: Linking

    func testLinkingWithACodeSignsInAndKeepsTheKey() async throws {
        server.on("/v1/account/code", reply: .json(#"{"expires_in":600,"resend_in":60}"#))
        server.on("/v1/account/verify", reply: Self.session(token: "t1", gamertag: "Nova", tag: 7))
        let store = makeStore()
        store.start()

        let answer = try await store.requestCode(purpose: .create, email: "nova@example.org", gamertag: "Nova")
        XCTAssertEqual(answer.resendIn, 60)
        XCTAssertNil(try keychain.read(), "the key is kept only once it is linked")
        let codeRequest = try XCTUnwrap(server.received("/v1/account/code").first)
        XCTAssertEqual(codeRequest.body["purpose"], .string("create"))
        XCTAssertEqual(codeRequest.body["gamertag"], .string("Nova"))
        XCTAssertEqual(codeRequest.body["language"], .string("es"))
        XCTAssertEqual(codeRequest.body["machine_id"]?.stringValue.flatMap { Data(base64Encoded: $0) }?.count, 32)

        try await store.confirmCode("123456")
        XCTAssertEqual(store.state, .signedIn)
        XCTAssertEqual(store.account?.displayName, "Nova#7")
        XCTAssertEqual(store.account?.id, 420)
        let verify = try XCTUnwrap(server.received("/v1/account/verify").first)
        XCTAssertEqual(verify.body["code"], .string("123456"))
        XCTAssertEqual(verify.body["title_id"], .string("A1B0A990"))
        XCTAssertEqual(verify.body["platform"], .string("Mac"))
        XCTAssertEqual(verify.body["client"], .string("alboria-app/0.1.0"))
        XCTAssertEqual(verify.body["machine_id"], codeRequest.body["machine_id"])
        try assertSignatureChecks(verify.body)

        let stored = try XCTUnwrap(try storedCredential())
        XCTAssertEqual(try DeviceKey(seed: stored.seed).publicKeyBase64, verify.body["public_key"]?.stringValue)
        XCTAssertEqual(stored.gamertag, "Nova")
        XCTAssertEqual(stored.accountId, 420)
    }

    func testTheAccountIdKeptWithTheKeyNamesTheAccountAtStart() async throws {
        try keepCredential(DeviceKey(), accountID: 77, gamertag: "Old", tag: 1)
        server.on("/v1/auth/session", reply: StubServer.Reply(status: 503, chunks: [Data("down".utf8)]))
        let store = makeStore()
        store.start()
        XCTAssertEqual(store.account, SessionStore.Account(id: 77, gamertag: "Old", tag: 1))
    }

    func testAKeptItemWithoutAnAccountIdNamesTheAccountOnlyOnceTheServerAnswers() async throws {
        try keepCredential(DeviceKey(), accountID: nil, gamertag: "Old", tag: 1)
        server.on("/v1/auth/session", reply: Self.session(token: "t1", accountID: 9))
        let store = makeStore()
        store.start()
        XCTAssertNil(store.account)
        try await eventually("signed in") { store.state == .signedIn }
        XCTAssertEqual(store.account?.id, 9)
        XCTAssertEqual(try storedCredential()?.accountId, 9, "the id is kept from now on")
    }

    func testSigningInToAnExistingAccountSendsNoGamertag() async throws {
        server.on("/v1/account/code", reply: .json(#"{"expires_in":600,"resend_in":60}"#))
        let store = makeStore()
        _ = try await store.requestCode(purpose: .signIn, email: "a@example.org", gamertag: "Ignored")
        let request = try XCTUnwrap(server.received("/v1/account/code").first)
        XCTAssertEqual(request.body["purpose"], .string("signin"))
        XCTAssertNil(request.body["gamertag"])
    }

    func testAWrongCodeLeavesTheLinkWaitingForTheRightOne() async throws {
        server.on("/v1/account/code", reply: .json(#"{"expires_in":600,"resend_in":60}"#))
        server.on("/v1/account/verify") { request in
            request.body["code"] == .string("111111")
                ? .json(#"{"error":"bad_code","message":"The code is not right","attempts_left":4}"#, status: 401)
                : Self.session(token: "t1")
        }
        let store = makeStore()
        store.start()
        _ = try await store.requestCode(purpose: .signIn, email: "a@example.org", gamertag: nil)
        do {
            try await store.confirmCode("111111")
            XCTFail("a wrong code was taken")
        } catch {
            XCTAssertEqual(error.code, "bad_code")
            XCTAssertEqual(error.attemptsLeft, 4)
        }
        XCTAssertEqual(store.state, .signedOut)
        try await store.confirmCode("222222")
        XCTAssertEqual(store.state, .signedIn)
        let keys = Set(server.received("/v1/account/verify").compactMap { $0.body["public_key"]?.stringValue })
        XCTAssertEqual(keys.count, 1, "both tries link the same new key")
    }

    func testConfirmingWithoutACodeRequestIsRefused() async {
        let store = makeStore()
        do {
            try await store.confirmCode("123456")
            XCTFail("confirmed without a request")
        } catch {
            XCTAssertEqual(error.code, "no_code_requested")
        }
    }

    // MARK: Tokens

    func testAnEndingTokenIsRenewedOnceForConcurrentCallers() async throws {
        try keepCredential(DeviceKey())
        let issued = Mutex(0)
        server.on("/v1/auth/session") { _ in Self.session(token: "t\(issued.withLock { $0 += 1; return $0 })") }
        let store = makeStore()
        store.start()
        try await eventually("signed in") { store.state == .signedIn }

        clock.advance(by: 3600 - 30)
        async let first = store.validToken()
        async let second = store.validToken()
        let tokens = try await [first, second]
        XCTAssertEqual(tokens, ["t2", "t2"])
        XCTAssertEqual(server.received("/v1/auth/session").count, 2)
    }

    func testASignedInRequestSignsInAgainOnceWhenTheServerForgotTheToken() async throws {
        try keepCredential(DeviceKey())
        let issued = Mutex(0)
        server.on("/v1/auth/session") { _ in Self.session(token: "t\(issued.withLock { $0 += 1; return $0 })") }
        server.on("/v1/account") { request in
            request.authorization == "Bearer t1"
                ? .json(#"{"error":"not_signed_in","message":"Sign in first"}"#, status: 401)
                : .json(#"{"email":"a@example.org"}"#)
        }
        let store = makeStore()
        store.start()
        try await eventually("signed in") { store.state == .signedIn }

        struct AccountAnswer: Decodable, Sendable { var email: String }
        let answer: AccountAnswer = try await store.send("/v1/account", body: [String: String]())
        XCTAssertEqual(answer.email, "a@example.org")
        XCTAssertEqual(server.received("/v1/account").map(\.authorization), ["Bearer t1", "Bearer t2"])
    }

    func testNoTokenWhileSignedOut() async {
        let store = makeStore()
        store.start()
        do {
            _ = try await store.validToken()
            XCTFail("a token while signed out")
        } catch {
            XCTAssertEqual(error, .notSignedIn)
        }
    }

    // MARK: Signing out

    func testSigningOutUnlinksTheDeviceAndForgetsTheKey() async throws {
        let key = DeviceKey()
        try keepCredential(key)
        server.on("/v1/auth/session", reply: Self.session(token: "t1"))
        server.on("/v1/account/devices/remove", reply: .json("{}"))
        let store = makeStore()
        store.start()
        try await eventually("signed in") { store.state == .signedIn }

        await store.signOut()
        XCTAssertEqual(store.state, .signedOut)
        XCTAssertNil(store.account)
        XCTAssertNil(try keychain.read())
        let remove = try XCTUnwrap(server.received("/v1/account/devices/remove").first)
        XCTAssertEqual(remove.authorization, "Bearer t1")
        XCTAssertEqual(remove.body["public_key"], .string(key.publicKeyBase64))
    }

    func testSigningOutWhileOfflineStillSignsOutOnThisMac() async throws {
        try keepCredential(DeviceKey())
        server.on("/v1/auth/session", reply: StubServer.Reply(status: 503, chunks: [Data("down".utf8)]))
        let store = makeStore()
        store.start()
        try await eventually("offline") { store.state == .offline }

        await store.signOut()
        XCTAssertEqual(store.state, .signedOut)
        XCTAssertNil(store.problem)
        XCTAssertNil(try keychain.read())
        XCTAssertTrue(server.received("/v1/account/devices/remove").isEmpty)
    }

    func testClientNameCarriesTheVersion() {
        XCTAssertEqual(SessionStore.clientName(version: "0.1.0"), "alboria-app/0.1.0")
        XCTAssertEqual(SessionStore.clientName(version: nil), "alboria-app/0.0.0")
    }

    // MARK: Helpers

    /// The proof in `body` is the key's signature of the context and the challenge.
    private func assertSignatureChecks(_ body: [String: JSONValue], file: StaticString = #filePath, line: UInt = #line) throws {
        let publicKey = try Curve25519.Signing.PublicKey(
            rawRepresentation: XCTUnwrap(body["public_key"]?.stringValue.flatMap { Data(base64Encoded: $0) }))
        let challenge = try XCTUnwrap(body["challenge"]?.stringValue.flatMap { Data(base64Encoded: $0) })
        let signature = try XCTUnwrap(body["signature"]?.stringValue.flatMap { Data(base64Encoded: $0) })
        XCTAssertTrue(publicKey.isValidSignature(signature, for: DeviceKey.authContext + challenge), file: file, line: line)
    }
}

/// A clock the tests move by hand.
final class TestClock: Sendable {
    private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    var now: Date { time.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        time.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}
