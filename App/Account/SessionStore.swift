import Foundation
import Observation
import OSLog

/// The player's Alboria account in the App: it signs this install in with its device key, keeps the
/// session alive and tells the views where it stands.
///
/// - At start, a key in the Keychain signs in by itself (`start`). Without one the App is signed
///   out until the player links it (SignInView).
/// - Linking: `requestCode` has the server email a code (to create an account, or for one that
///   exists), then `confirmCode` links a new key to it and signs in. The key is kept only once it is
///   linked, so an abandoned attempt leaves nothing behind.
/// - Signed in, the token is renewed `renewBefore` before it ends: the server has no refresh request
///   and keeps tokens only in memory, so the key simply signs in again. `validToken` renews on
///   demand too, and a request answered 401 (the server restarted) signs in again and is sent once
///   more (`send`).
/// - When the server cannot be reached the App is `offline` and tries again by itself, after
///   `firstRetry`, doubled each time up to `longestRetry` (or after the server's `retry_in`).
/// - While signed in, the events channel (EventStream) stays open, which makes the player online for
///   their friends; each new token opens it again.
/// - Signing out unlinks this device from the account on the server, when it can be reached, and
///   forgets the key.
@MainActor
@Observable
final class SessionStore {
    /// Where the account stands.
    enum State: Equatable, Sendable {
        /// No device key: nobody is signed in on this install.
        case signedOut
        /// A key is signing in: at start, or after being offline.
        case signingIn
        /// A valid token signs requests.
        case signedIn
        /// The server cannot be reached; the store tries again by itself.
        case offline
        /// The server refuses this install (banned, or the App too old): `problem` says why.
        case refused
    }

    /// Who the account is, as the server last named it (kept in the Keychain with the key, so the
    /// App can name the player before the server answers).
    struct Account: Codable, Equatable, Sendable {
        var gamertag: String
        var tag: Int

        /// "Gamertag#tag", as the server writes it.
        var displayName: String { "\(gamertag)#\(tag)" }
    }

    /// What the Keychain item holds: the key's seed and the account it was linked to.
    struct StoredCredential: Codable, Equatable, Sendable {
        var seed: Data
        var gamertag: String?
        var tag: Int?
    }

    /// Waits; tests replace it to run timers without waiting.
    typealias Sleeper = @Sendable (Duration) async throws -> Void

    /// How long before a token ends it is renewed.
    static let renewBefore: TimeInterval = 300
    /// A token closer than this to its end is renewed before it is handed out.
    static let tokenMargin: TimeInterval = 60
    /// The first wait before trying an unreachable server again, doubled each time up to the longest.
    static let firstRetry: TimeInterval = 15
    static let longestRetry: TimeInterval = 300

    private(set) var state: State = .signedOut
    /// The signed-in (or last known) account; nil when signed out or not yet known.
    private(set) var account: Account?
    /// False for an account made while the server sent no codes, until its email is proved.
    private(set) var emailVerified = true
    /// What the player should know about the current state, such as why they were signed out or why
    /// the server refused; nil when there is nothing to say.
    private(set) var problem: String?

    /// What the App calls itself to the server: `alboria-app/<version>` (auth.ts `clientOf`).
    @ObservationIgnored let clientName: String
    /// The language the server writes its emails in.
    @ObservationIgnored let language: String
    @ObservationIgnored let api: APIClient
    /// The events channel; nil when the store runs without one (tests).
    @ObservationIgnored private(set) var events: EventStream?
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private let sleep: Sleeper
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let log: Logger

    @ObservationIgnored private var key: DeviceKey?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var tokenExpires: Date?
    /// The link waiting for its code: the new key and what the code was asked for.
    @ObservationIgnored private var pending: (key: DeviceKey, purpose: APIClient.CodePurpose, email: String, gamertag: String?)?
    /// The one sign-in under way, which every caller that needs a token waits for.
    @ObservationIgnored private var inFlight: Task<Result<String, APIError>, Never>?
    /// The next renewal or retry.
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Bumped whenever the key changes (linked, signed out), so answers to older requests are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var retryDelay = SessionStore.firstRetry
    @ObservationIgnored private var started = false

    init(api: APIClient, keychain: KeychainStore, clientName: String, language: String, logSubsystem: String,
         eventsChannel: Bool = true, sleep: @escaping Sleeper = { try await Task.sleep(for: $0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.keychain = keychain
        self.clientName = clientName
        self.language = language
        self.sleep = sleep
        self.now = now
        self.log = Logger(subsystem: logSubsystem, category: "account")
        if eventsChannel {
            events = EventStream(api: api, log: Logger(subsystem: logSubsystem, category: "events"), sleep: sleep) { [weak self] stale in
                guard let self else { throw APIError.notSignedIn }
                return try await self.validToken(replacing: stale)
            }
        }
    }

    /// The store for this install: its server, its Keychain item and its version.
    static func forApp(identity: AppIdentity, api: APIConfig = .current) -> SessionStore {
        SessionStore(api: APIClient(baseURL: api.baseURL),
                     keychain: .deviceCredential(identity: identity, api: api),
                     clientName: clientName(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String),
                     language: Locale.current.language.languageCode?.identifier ?? "en",
                     logSubsystem: identity.bundleIdentifier)
    }

    /// `alboria-app/<x.y.z>`; a build without a version calls itself 0.0.0, which the server refuses
    /// as too old rather than taking it for a release.
    static func clientName(version: String?) -> String {
        "alboria-app/\(version.flatMap { $0.isEmpty ? nil : $0 } ?? "0.0.0")"
    }

    // MARK: Starting

    /// Reads the device key and, if there is one, signs in. Runs once; later calls do nothing.
    func start() {
        guard !started else { return }
        started = true
        let stored: StoredCredential?
        do {
            stored = try keychain.read().map { try JSONDecoder().decode(StoredCredential.self, from: $0) }
        } catch {
            log.error("The device credential could not be read: \(String(describing: error), privacy: .public)")
            problem = AccountText.keychainUnreadable
            state = .signedOut
            return
        }
        guard let stored, let key = try? DeviceKey(seed: stored.seed) else {
            log.info("No device key: signed out")
            state = .signedOut
            return
        }
        self.key = key
        if let gamertag = stored.gamertag { account = Account(gamertag: gamertag, tag: stored.tag ?? 0) }
        log.info("Signing in to \(self.api.baseURL.absoluteString, privacy: .public)")
        state = .signingIn
        Task { _ = await signInShared() }
    }

    /// Tries to sign in now instead of waiting for the next retry (the "Try again" button).
    func retryNow() {
        guard key != nil, state == .offline || state == .refused else { return }
        timer?.cancel()
        Task { _ = await signInShared() }
    }

    // MARK: Tokens and signed-in requests

    /// A token that is valid for at least `tokenMargin` more seconds, signing in again when needed.
    /// `stale` is a token the server just refused: it is dropped first, so a new one is made.
    func validToken(replacing stale: String? = nil) async throws(APIError) -> String {
        if let stale, stale == token {
            token = nil
            tokenExpires = nil
        }
        if let token, let tokenExpires, tokenExpires.timeIntervalSince(now()) > Self.tokenMargin {
            return token
        }
        guard key != nil else { throw APIError.notSignedIn }
        return try await signInShared().get()
    }

    /// A signed-in POST. When the server no longer knows the token (it restarted), the store signs
    /// in again and sends the request once more.
    func send<Body: Encodable & Sendable, Answer: Decodable & Sendable>(_ path: String, body: Body,
                                                  as answer: Answer.Type = Answer.self) async throws(APIError) -> Answer {
        let token = try await validToken()
        do {
            return try await api.post(path, body: body, token: token)
        } catch {
            guard error.kind == .sessionLost else { throw error }
            let fresh = try await validToken(replacing: token)
            return try await api.post(path, body: body, token: fresh)
        }
    }

    // MARK: Linking this install

    /// Has the server email a code to `email`: to create an account with `gamertag`, or to sign in
    /// to the account the email has. The new key it will link is made here and kept only in memory
    /// until the code is confirmed.
    func requestCode(purpose: APIClient.CodePurpose, email: String, gamertag: String?) async throws(APIError) -> APIClient.CodeAnswer {
        let key = pending?.key ?? DeviceKey()
        let answer = try await api.requestCode(purpose: purpose, email: email, gamertag: gamertag, language: language,
                                               machineID: MachineID.hash(fallbackKey: key.publicKeyBase64))
        pending = (key, purpose, email, gamertag)
        return answer
    }

    /// Links the new key with the emailed code and signs in. `code` is nil when the server sends no
    /// codes (the account is then made unverified).
    func confirmCode(_ code: String?) async throws(APIError) {
        guard let pending else {
            throw APIError(kind: .refused, status: 0, code: "no_code_requested", message: "Ask for a code first")
        }
        let asked = generation
        let answer = try await api.verify(key: pending.key, client: clientName, purpose: pending.purpose, email: pending.email,
                                          code: code, gamertag: pending.gamertag, language: language,
                                          machineID: MachineID.hash(fallbackKey: pending.key.publicKeyBase64))
        guard asked == generation else { return }
        // Linked: the new key replaces any old one, and whatever the old key was waiting for is dropped.
        generation += 1
        timer?.cancel()
        inFlight = nil
        key = pending.key
        self.pending = nil
        account = nil
        log.info("Linked this install to an account")
        accept(answer)
    }

    /// Forgets a code request the player abandoned.
    func cancelLink() {
        pending = nil
    }

    // MARK: Signing out

    /// Signs this install out: unlinks the device from the account on the server (so the key is
    /// worthless even if it were ever copied), then forgets the key. When the server cannot be
    /// reached the device stays in the account's list, from which another device or the website can
    /// remove it; this Mac is signed out either way.
    func signOut() async {
        if let key, state != .signedOut {
            do throws(APIError) {
                let token = try await validToken()
                do {
                    try await api.removeDevice(publicKey: key.publicKeyBase64, token: token)
                } catch {
                    guard error.kind == .sessionLost else { throw error }
                    try await api.removeDevice(publicKey: key.publicKeyBase64, token: try await validToken(replacing: token))
                }
                log.info("Unlinked this install from the account")
            } catch {
                log.error("Could not unlink this install (\(error.code, privacy: .public)); signing out on this Mac anyway")
            }
        }
        generation += 1
        timer?.cancel()
        timer = nil
        inFlight = nil
        if let events { await events.stop() }
        forgetCredential()
        key = nil
        token = nil
        tokenExpires = nil
        pending = nil
        account = nil
        emailVerified = true
        problem = nil
        state = .signedOut
        log.info("Signed out")
    }

    // MARK: Internals

    /// Waits for the sign-in under way, or starts one: concurrent callers share a single request.
    private func signInShared() async -> Result<String, APIError> {
        if let inFlight { return await inFlight.value }
        let task = Task { await self.signInOnce() }
        inFlight = task
        let result = await task.value
        if inFlight == task { inFlight = nil }
        return result
    }

    private func signInOnce() async -> Result<String, APIError> {
        guard let key else { return .failure(.notSignedIn) }
        let asked = generation
        if state != .signedIn { state = .signingIn }
        do {
            let answer = try await api.signIn(key: key, client: clientName)
            guard asked == generation else { return .failure(.notSignedIn) }
            accept(answer)
            return .success(answer.token)
        } catch {
            guard asked == generation else { return .failure(error) }
            signInFailed(error)
            return .failure(error)
        }
    }

    /// Takes a session the server gave: keeps its token, renews it before it ends and opens the
    /// events channel on it.
    private func accept(_ answer: APIClient.SessionAnswer) {
        let lifetime = TimeInterval(answer.expiresIn ?? 3600)
        token = answer.token
        tokenExpires = now().addingTimeInterval(lifetime)
        retryDelay = Self.firstRetry
        problem = nil
        emailVerified = answer.emailVerified ?? true
        let named = Account(gamertag: answer.gamertag, tag: answer.tag)
        if named != account {
            account = named
            saveCredential()
        }
        state = .signedIn
        log.info("Signed in as \(named.displayName, privacy: .public) for \(Int(lifetime)) s")
        schedule(after: max(60, lifetime - Self.renewBefore)) { _ = await $0.signInShared() }
        if let events { Task { await events.start() } }
    }

    private func signInFailed(_ error: APIError) {
        token = nil
        tokenExpires = nil
        if let events { Task { await events.stop() } }
        switch error.code {
        case "no_account":
            // The server no longer links this key (the device was removed, or the account deleted):
            // the key is worth nothing now, so it goes, and the player links again.
            log.info("The server no longer links this install's key: signed out")
            forgetCredential()
            key = nil
            account = nil
            problem = AccountText.unlinked
            state = .signedOut
        case "banned", "client_too_old":
            log.error("The server refuses this install: \(error.code, privacy: .public)")
            problem = AccountText.message(for: error)
            state = .refused
        default:
            let wait = error.retryIn.map(TimeInterval.init) ?? retryDelay
            retryDelay = min(retryDelay * 2, Self.longestRetry)
            log.info("Offline (\(error.code, privacy: .public)); signing in again in \(Int(wait)) s")
            problem = AccountText.message(for: error)
            state = .offline
            schedule(after: wait) { _ = await $0.signInShared() }
        }
    }

    /// Runs `action` after `seconds`, replacing the timer already set.
    private func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor (SessionStore) async -> Void) {
        timer?.cancel()
        let sleep = self.sleep
        timer = Task { [weak self] in
            do { try await sleep(.seconds(seconds)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            await action(self)
        }
    }

    /// Keeps the key and the account's name in the Keychain. A failure is told to the player: they
    /// stay signed in now but will be asked to sign in again next time.
    private func saveCredential() {
        guard let key else { return }
        do {
            let stored = StoredCredential(seed: key.seed, gamertag: account?.gamertag, tag: account?.tag)
            try keychain.write(try JSONEncoder().encode(stored))
        } catch {
            log.error("The device credential could not be kept: \(String(describing: error), privacy: .public)")
            problem = AccountText.notKept
        }
    }

    private func forgetCredential() {
        do {
            try keychain.delete()
        } catch {
            log.error("The device credential could not be deleted: \(String(describing: error), privacy: .public)")
        }
    }
}
