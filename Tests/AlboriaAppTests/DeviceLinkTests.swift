import CryptoKit
import Synchronization
import XCTest
@testable import AlboriaApp

/// Linking this install by a launcher's approval (`SessionStore.linkByLauncher`) and its two requests,
/// against a stub server with the tests' own Keychain item.
@MainActor
final class DeviceLinkTests: XCTestCase {
    private var server: StubServer!
    private var keychain: KeychainStore!
    private var sleeps: SleepRecorder!
    private var clock: TestClock!

    private static let poll = "poll-secret"
    private static let code = "ABCD-EFGH"

    override func setUp() async throws {
        server = StubServer()
        keychain = KeychainStore(service: "org.alboria.app.dev.tests: device link test", account: UUID().uuidString)
        sleeps = SleepRecorder()
        clock = TestClock()
        server.on("/v1/auth/challenge", reply: .json(#"{"challenge":"\#(Data(repeating: 7, count: 32).base64EncodedString())","expires_in":60}"#))
        server.on("/v1/account/device-link", reply: .json(#"{"code":"\#(Self.code)","poll":"\#(Self.poll)","expires_in":120}"#))
    }

    override func tearDown() async throws {
        try? keychain.delete()
    }

    private func makeStore(sleep: SessionStore.Sleeper? = nil) -> SessionStore {
        let clock = self.clock!
        return SessionStore(api: APIClient(baseURL: server.baseURL, session: server.session()), keychain: keychain,
                            clientName: SessionStore.clientName(version: "0.1.0"), language: "es",
                            logSubsystem: "org.alboria.app.dev.tests", eventsChannel: false,
                            sleep: sleep ?? sleeps.sleeper, now: { clock.now })
    }

    /// The poll answers `states` in turn (the last one again once they run out), and the poll with a
    /// proof answers `finish`.
    private func onPoll(_ states: [String], finish: StubServer.Reply = DeviceLinkTests.linked(token: "t-new")) {
        let left = Mutex(states)
        server.on("/v1/account/device-link/poll") { request in
            if request.body["public_key"] != nil { return finish }
            let state = left.withLock { left in left.count > 1 ? left.removeFirst() : left[0] }
            return .json(#"{"state":"\#(state)"}"#)
        }
    }

    nonisolated private static func linked(token: String, accountID: Int = 501) -> StubServer.Reply {
        .json(#"{"state":"linked","token":"\#(token)","expires_in":3600,"account_id":\#(accountID),"gamertag":"Nova","tag":7,"lambency":false,"tester":false,"email_verified":true,"verify_by":null,"virtual_ip":"10.0.0.9"}"#)
    }

    /// Signs a store in with a kept key, as an App already signed in to account 420 (Carol#42).
    private func signedInStore(key: DeviceKey, sleep: SessionStore.Sleeper? = nil) async throws -> SessionStore {
        let stored = SessionStore.StoredCredential(seed: key.seed, accountId: 420, gamertag: "Carol", tag: 42)
        try keychain.write(try JSONEncoder().encode(stored))
        server.on("/v1/auth/session", reply: SessionStoreTests.session(token: "t-old"))
        server.on("/v1/account/devices/remove", reply: .json("{}"))
        let store = makeStore(sleep: sleep)
        store.start()
        try await eventually("signed in") { store.state == .signedIn }
        return store
    }

    private func events(of stream: AsyncStream<SessionStore.DeviceLinkEvent>) async -> [SessionStore.DeviceLinkEvent] {
        var events: [SessionStore.DeviceLinkEvent] = []
        for await event in stream { events.append(event) }
        return events
    }

    private func storedCredential() throws -> SessionStore.StoredCredential? {
        try keychain.read().map { try JSONDecoder().decode(SessionStore.StoredCredential.self, from: $0) }
    }

    private var proofPolls: [StubServer.Received] {
        server.received("/v1/account/device-link/poll").filter { $0.body["public_key"] != nil }
    }

    private let nova = SessionStore.Account(id: 501, gamertag: "Nova", tag: 7)

    // MARK: The happy path

    func testALinkShowsTheCodeThenTakesTheAccountThatApproves() async throws {
        onPoll(["pending", "approved"])
        sleeps.allow(2)
        let store = makeStore()
        store.start()

        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events, [.code(Self.code, expiresAt: clock.now.addingTimeInterval(120)), .linked(nova)])
        XCTAssertEqual(store.state, .signedIn)
        XCTAssertEqual(store.account, nova)

        let ask = try XCTUnwrap(server.received("/v1/account/device-link").first)
        XCTAssertEqual(ask.body["title_id"], .string("A1B0A990"))
        XCTAssertEqual(ask.body["platform"], .string("Mac"))
        XCTAssertEqual(ask.body["language"], .string("es"))
        XCTAssertEqual(ask.body["client"], .string("alboria-app/0.1.0"))
        XCTAssertEqual(ask.body["machine_id"]?.stringValue.flatMap { Data(base64Encoded: $0) }?.count, 32)
        try assertSignatureChecks(ask.body)

        let polls = server.received("/v1/account/device-link/poll")
        XCTAssertEqual(polls.count, 3)
        XCTAssertEqual(polls.dropLast().map(\.body), [["poll": .string(Self.poll)], ["poll": .string(Self.poll)]],
                       "the poll sends only the secret until the code is approved")
        let finish = try XCTUnwrap(polls.last)
        XCTAssertEqual(finish.body["poll"], .string(Self.poll))
        XCTAssertEqual(finish.body["public_key"], ask.body["public_key"], "the key that asked is the one linked")
        try assertSignatureChecks(finish.body)

        let stored = try XCTUnwrap(try storedCredential())
        XCTAssertEqual(try DeviceKey(seed: stored.seed).publicKeyBase64, ask.body["public_key"]?.stringValue)
        XCTAssertEqual(stored.accountId, 501)
        let token = try await store.validToken()
        XCTAssertEqual(token, "t-new")
        // Two polls two seconds apart, then the new token's renewal.
        try await eventually("the renewal is set") { self.sleeps.waits.count == 3 }
        XCTAssertEqual(sleeps.waits, [.seconds(2), .seconds(2), .seconds(3300)])
    }

    // MARK: Endings without an account

    func testARefusedCodeLeavesTheStoreSignedOut() async throws {
        onPoll(["pending", "refused"])
        sleeps.allow(2)
        let store = makeStore()
        store.start()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .refused)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(store.state, .signedOut)
        XCTAssertNil(try keychain.read())
        XCTAssertTrue(proofPolls.isEmpty)
    }

    func testACodeTheServerExpiresEndsExpired() async throws {
        onPoll(["expired"])
        sleeps.allow(1)
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .expired)
        XCTAssertNil(try keychain.read())
    }

    func testACodePastItsTimeOnThisMacsClockEndsExpired() async throws {
        let clock = self.clock!
        server.on("/v1/account/device-link/poll") { _ in
            clock.advance(by: 70)
            return .json(#"{"state":"pending"}"#)
        }
        sleeps.allow(3)
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .expired)
        XCTAssertEqual(server.received("/v1/account/device-link/poll").count, 2,
                       "after 140 s of a 120 s code it stops polling by itself")
    }

    func testAnotherKeysProofIsExpired() async throws {
        onPoll(["approved"], finish: .json(#"{"state":"expired"}"#))
        sleeps.allow(1)
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .expired)
        XCTAssertEqual(store.state, .signedOut)
        XCTAssertNil(try keychain.read())
    }

    func testAnAccountGoneWhenLinkingIsRefused() async throws {
        onPoll(["approved"], finish: .json(#"{"state":"refused"}"#))
        sleeps.allow(1)
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .refused)
        XCTAssertNil(try keychain.read())
    }

    // MARK: Failures

    func testABanFoundWhenLinkingFails() async throws {
        onPoll(["approved"], finish: .json(#"{"error":"banned","message":"Cheating"}"#, status: 403))
        sleeps.allow(1)
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .failed("This account or Mac can't use Alboria: Cheating"))
        XCTAssertNil(try keychain.read())
    }

    func testRefusalsWhenAskingForACodeFailWithoutACode() async throws {
        let cases: [(status: Int, body: String, message: String)] = [
            (429, #"{"error":"too_many_requests","message":"Try again later","retry_in":3600}"#, "Too many tries. Try again in 60 min."),
            (426, #"{"error":"client_too_old","message":"Update"}"#, "Update the Alboria App to use your account."),
            (403, #"{"error":"banned","message":"This computer"}"#, "This account or Mac can't use Alboria: This computer"),
            (401, #"{"error":"bad_signature","message":"The signature does not match"}"#, "The signature does not match"),
            (400, #"{"error":"bad_request","message":"machine_id is required"}"#, "machine_id is required"),
        ]
        for refusal in cases {
            server.on("/v1/account/device-link", reply: .json(refusal.body, status: refusal.status))
            let store = makeStore()
            let events = await events(of: store.linkByLauncher())
            XCTAssertEqual(events, [.failed(refusal.message)], "HTTP \(refusal.status)")
        }
        XCTAssertTrue(server.received("/v1/account/device-link/poll").isEmpty)
        XCTAssertNil(try keychain.read())
    }

    func testAnUnreachableServerWhenAskingAsksForANewCode() async throws {
        server.on("/v1/account/device-link", reply: StubServer.Reply(status: 502, chunks: [Data("<html>down</html>".utf8)]))
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events, [.failed("Alboria can't be reached right now. Check your connection and get a new code.")])
    }

    func testAPollTheServerCannotAnswerIsTriedAgain() async throws {
        let polls = Mutex(0)
        server.on("/v1/account/device-link/poll") { request in
            if request.body["public_key"] != nil { return Self.linked(token: "t-new") }
            return polls.withLock { $0 += 1; return $0 } == 1
                ? StubServer.Reply(status: 502, chunks: [Data("<html>down</html>".utf8)])
                : .json(#"{"state":"approved"}"#)
        }
        sleeps.allow(2)
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .linked(nova))
    }

    func testPollingTooOftenWaitsTheServersRetryIn() async throws {
        let polls = Mutex(0)
        server.on("/v1/account/device-link/poll") { request in
            if request.body["public_key"] != nil { return Self.linked(token: "t-new") }
            return polls.withLock { $0 += 1; return $0 } == 1
                ? .json(#"{"error":"too_many_requests","message":"Slow down","retry_in":10}"#, status: 429)
                : .json(#"{"state":"approved"}"#)
        }
        sleeps.allow(2)
        let store = makeStore()
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .linked(nova))
        XCTAssertEqual(Array(sleeps.waits.prefix(2)), [.seconds(2), .seconds(10)])
    }

    // MARK: Stopping

    func testStoppingReadingStopsPollingAndKeepsTheOldSession() async throws {
        onPoll(["pending"])
        let oldKey = DeviceKey()
        // Real (short) waits, so polling goes on until the attempt is cancelled.
        let store = try await signedInStore(key: oldKey, sleep: { wait in
            try await Task.sleep(for: wait <= .seconds(2) ? .milliseconds(20) : .seconds(3600))
        })
        let stream = store.linkByLauncher()
        let seen = Mutex<[SessionStore.DeviceLinkEvent]>([])
        let consumer = Task { for await event in stream { seen.withLock { $0.append(event) } } }
        try await eventually("polling") { self.server.received("/v1/account/device-link/poll").count >= 2 }
        consumer.cancel()
        try await Task.sleep(for: .milliseconds(100))
        let pollsAfterCancel = server.received("/v1/account/device-link/poll").count
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(server.received("/v1/account/device-link/poll").count, pollsAfterCancel, "no poll after cancelling")
        XCTAssertEqual(seen.withLock { $0 }.count, 1, "only the code")
        XCTAssertEqual(store.state, .signedIn)
        XCTAssertEqual(store.account?.id, 420)
        XCTAssertEqual(try storedCredential()?.seed, oldKey.seed)
        XCTAssertTrue(server.received("/v1/account/devices/remove").isEmpty)
    }

    // MARK: Switching accounts

    func testSwitchingUnlinksTheOldKeyOnlyOnceTheNewOneIsLinked() async throws {
        let oldKey = DeviceKey()
        let store = try await signedInStore(key: oldKey)
        onPoll(["approved"])
        sleeps.allow(1)
        let events = await events(of: store.linkByLauncher())
        XCTAssertEqual(events.last, .linked(nova))
        XCTAssertEqual(store.account, nova)

        let all = server.received()
        let finishAt = try XCTUnwrap(all.firstIndex { $0.path == "/v1/account/device-link/poll" && $0.body["public_key"] != nil })
        let removeAt = try XCTUnwrap(all.firstIndex { $0.path == "/v1/account/devices/remove" })
        XCTAssertGreaterThan(removeAt, finishAt, "the old key is unlinked after the new one is linked")
        XCTAssertEqual(all[removeAt].body["public_key"], .string(oldKey.publicKeyBase64))
        XCTAssertEqual(all[removeAt].authorization, "Bearer t-old", "with the old account's token")
        XCTAssertEqual(server.received("/v1/account/devices/remove").count, 1)
        XCTAssertNotEqual(try storedCredential()?.seed, oldKey.seed)
        let token = try await store.validToken()
        XCTAssertEqual(token, "t-new")
    }

    func testASwitchThatDoesNotLinkKeepsTheOldAccount() async throws {
        let oldKey = DeviceKey()
        let store = try await signedInStore(key: oldKey)
        let endings: [(poll: [String], finish: StubServer.Reply)] = [
            (["refused"], Self.linked(token: "unused")),
            (["expired"], Self.linked(token: "unused")),
            (["approved"], .json(#"{"error":"banned","message":"No"}"#, status: 403)),
        ]
        for ending in endings {
            onPoll(ending.poll, finish: ending.finish)
            sleeps.allow(1)
            let events = await events(of: store.linkByLauncher())
            XCTAssertTrue(events.last?.isEnding == true)
            XCTAssertEqual(store.state, .signedIn)
            XCTAssertEqual(store.account?.id, 420)
        }
        XCTAssertTrue(server.received("/v1/account/devices/remove").isEmpty)
        XCTAssertEqual(try storedCredential()?.seed, oldKey.seed)
    }

    // MARK: The newest action wins

    /// The poll with a proof is held until the test lets it answer, so something can happen meanwhile.
    private func holdFinish() -> DispatchSemaphore {
        let gate = DispatchSemaphore(value: 0)
        server.on("/v1/account/device-link/poll") { request in
            guard request.body["public_key"] != nil else { return .json(#"{"state":"approved"}"#) }
            var reply = Self.linked(token: "t-late")
            reply.heldUntil = gate
            return reply
        }
        return gate
    }

    func testALinkThatEndsAfterSigningOutIsUnlinkedAtOnce() async throws {
        let gate = holdFinish()
        server.on("/v1/account/devices/remove", reply: .json("{}"))
        sleeps.allow(1)
        let store = makeStore()
        store.start()
        let stream = store.linkByLauncher()
        let collected = Task { await self.events(of: stream) }
        try await eventually("linking") { !self.proofPolls.isEmpty }

        await store.signOut()
        gate.signal()
        let events = await collected.value
        XCTAssertEqual(events.count, 1, "only the code: signing out stopped the attempt")
        try await eventually("the late key is unlinked") { !self.server.received("/v1/account/devices/remove").isEmpty }
        let remove = try XCTUnwrap(server.received("/v1/account/devices/remove").first)
        XCTAssertEqual(remove.body["public_key"], proofPolls.first?.body["public_key"])
        XCTAssertEqual(remove.authorization, "Bearer t-late", "with the late link's own token")
        XCTAssertEqual(store.state, .signedOut)
        XCTAssertNil(try keychain.read())
    }

    func testALinkThatEndsAfterAnEmailSignInIsUnlinkedAndTheEmailAccountKept() async throws {
        let gate = holdFinish()
        server.on("/v1/account/devices/remove", reply: .json("{}"))
        server.on("/v1/account/code", reply: .json(#"{"expires_in":600,"resend_in":60}"#))
        server.on("/v1/account/verify", reply: SessionStoreTests.session(token: "t-email", accountID: 900, gamertag: "Mail", tag: 3))
        sleeps.allow(1)
        let store = makeStore()
        store.start()
        let stream = store.linkByLauncher()
        let collected = Task { await self.events(of: stream) }
        try await eventually("linking") { !self.proofPolls.isEmpty }

        _ = try await store.requestCode(purpose: .signIn, email: "mail@example.org", gamertag: nil)
        try await store.confirmCode("123456")
        gate.signal()
        let events = await collected.value
        XCTAssertEqual(events.last, .failed(AccountText.linkSuperseded))
        XCTAssertEqual(store.account?.id, 900, "the email sign-in, which came last, is kept")
        let remove = try XCTUnwrap(server.received("/v1/account/devices/remove").first)
        XCTAssertEqual(remove.body["public_key"], proofPolls.first?.body["public_key"])
        XCTAssertEqual(remove.authorization, "Bearer t-late")
        XCTAssertEqual(try storedCredential()?.accountId, 900)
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

/// The email sign-in embedded in another sheet (Azura's hand-over in local mode): how it reports.
@MainActor
final class EmbeddedSignInTests: XCTestCase {
    private var server: StubServer!
    private var keychain: KeychainStore!

    override func setUp() async throws {
        server = StubServer()
        keychain = KeychainStore(service: "org.alboria.app.dev.tests: embedded sign-in test", account: UUID().uuidString)
        server.on("/v1/auth/challenge", reply: .json(#"{"challenge":"\#(Data(repeating: 5, count: 32).base64EncodedString())","expires_in":60}"#))
        server.on("/v1/account/code", reply: .json(#"{"expires_in":600,"resend_in":60}"#))
        server.on("/v1/account/verify") { request in
            request.body["code"] == .string("111111")
                ? .json(#"{"error":"bad_code","message":"The code is not right","attempts_left":4}"#, status: 401)
                : SessionStoreTests.session(token: "t1", accountID: 314, gamertag: "Nova", tag: 7)
        }
    }

    override func tearDown() async throws {
        try? keychain.delete()
    }

    private func makeStore() -> SessionStore {
        SessionStore(api: APIClient(baseURL: server.baseURL, session: server.session()), keychain: keychain,
                     clientName: "alboria-app/0.1.0", language: "es", logSubsystem: "org.alboria.app.dev.tests",
                     eventsChannel: false, sleep: { _ in throw CancellationError() })
    }

    func testAConfirmedCodeTellsTheSheetOnceWithTheAccount() async throws {
        let store = makeStore()
        var finished: [SessionStore.Account?] = []
        let completion = SignInCompletion { finished.append($0) }
        _ = try await store.requestCode(purpose: .signIn, email: "nova@example.org", gamertag: nil)

        try await SignInView.confirm("123456", in: store, completion: completion)
        completion.finish(with: nil)
        XCTAssertEqual(finished, [SessionStore.Account(id: 314, gamertag: "Nova", tag: 7)], "once, with the account and its id")
    }

    func testAWrongCodeTellsNobody() async throws {
        let store = makeStore()
        var finished: [SessionStore.Account?] = []
        let completion = SignInCompletion { finished.append($0) }
        _ = try await store.requestCode(purpose: .signIn, email: "nova@example.org", gamertag: nil)
        do {
            try await SignInView.confirm("111111", in: store, completion: completion)
            XCTFail("a wrong code was taken")
        } catch {
            XCTAssertEqual(error.code, "bad_code")
        }
        XCTAssertTrue(finished.isEmpty)
        XCTAssertFalse(completion.isFinished)
    }

    func testBackTellsTheSheetWithoutAnAccount() {
        var finished: [SessionStore.Account?] = []
        let completion = SignInCompletion { finished.append($0) }
        completion.finish(with: nil)
        completion.finish(with: SessionStore.Account(id: 1, gamertag: "Late", tag: 1))
        XCTAssertEqual(finished, [nil])
    }
}
