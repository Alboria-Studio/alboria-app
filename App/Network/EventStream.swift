import Foundation
import OSLog

/// An event the server pushes down the account's events channel (alboria-server src/presence.ts and
/// src/friendsApi.ts). The ones the app knows get their own case; any other arrives as `other`, so
/// a new server event never breaks the stream and can be modelled when something needs it.
enum ServerEvent: Equatable, Sendable {
    /// A friend's presence changed: their account ID and their presence as the server shows it
    /// (`status`, `clients`, `title_id`…, see presence.ts `publicPresence`).
    case presence(accountID: Int, presence: JSONValue)
    /// The friends lists changed: read them again (`POST /v1/friends`).
    case friends
    /// Someone sent a friend request.
    case friendRequest(accountID: Int, name: String)
    /// A friend invited the player to their room (`id`, `from`, `title_id`, `expires_at`).
    case invitation(JSONValue)
    /// An invitation went away (accepted, declined, expired or its room closed).
    case invitationGone(id: String)
    /// The player's party changed; `data` may say why they were removed.
    case party(JSONValue)
    /// Any other event, with its data as JSON (`null` when it is not JSON).
    case other(name: String, data: JSONValue)

    /// The typed event for a raw one. Data that is not the expected shape falls back to `other`.
    init(_ event: ServerSentEvent) {
        let data = (try? JSONDecoder().decode(JSONValue.self, from: Data(event.data.utf8))) ?? .null
        switch event.name {
        case "presence":
            if let id = data["id"]?.intValue, let presence = data["presence"] {
                self = .presence(accountID: id, presence: presence)
                return
            }
        case "friends":
            self = .friends
            return
        case "friend_request":
            if let id = data["id"]?.intValue, let name = data["name"]?.stringValue {
                self = .friendRequest(accountID: id, name: name)
                return
            }
        case "invitation":
            self = .invitation(data)
            return
        case "invitation_gone":
            if let id = data["id"]?.stringValue {
                self = .invitationGone(id: id)
                return
            }
        case "party":
            self = .party(data)
            return
        default:
            break
        }
        self = .other(name: event.name, data: data)
    }
}

/// Keeps the account's events channel open: `GET /v1/events`, a response that never ends, in which
/// the server pushes Server-Sent Events as things happen.
///
/// The account is online for its friends only while a program keeps a channel open (plus a minute
/// of grace on the server), and the server closes the channel when the token it was opened with
/// ends. So the stream opens it again whenever it drops: after `firstRetry`, doubled each time up
/// to `longestRetry`, and back to `firstRetry` once a channel stayed open `healthyAfter`. A channel
/// refused with 401 asks the token provider for a new token before the next try.
///
/// Later code (the presence publisher, the friends store) listens with `subscribe()`; each
/// subscriber gets every event from then on.
actor EventStream {
    /// Gives a valid token. `stale` is a token the server just refused, which must not be given again.
    typealias TokenProvider = @Sendable (_ stale: String?) async throws -> String
    /// Waits; tests replace it to run reconnections without waiting.
    typealias Sleeper = @Sendable (Duration) async throws -> Void

    static let firstRetry: Duration = .seconds(2)
    static let longestRetry: Duration = .seconds(300)
    static let healthyAfter: Duration = .seconds(60)

    /// Whether a channel is open now.
    private(set) var connected = false
    /// Channels opened since the stream was created (for diagnostics and tests).
    private(set) var connections = 0

    private let api: APIClient
    private let token: TokenProvider
    private let sleep: Sleeper
    private let log: Logger
    private var loop: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<ServerEvent>.Continuation] = [:]

    init(api: APIClient, log: Logger, sleep: @escaping Sleeper = { try await Task.sleep(for: $0) },
         token: @escaping TokenProvider) {
        self.api = api
        self.log = log
        self.sleep = sleep
        self.token = token
    }

    /// Every event from now on, until the caller stops listening. The stream itself keeps running
    /// across sign-ins, so a subscriber does not need to subscribe again after a reconnection.
    func subscribe() -> AsyncStream<ServerEvent> {
        let (stream, continuation) = AsyncStream<ServerEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    /// Opens the channel, closing any open one first: called after each sign-in, so the channel always
    /// runs on the newest token.
    func start() {
        loop?.cancel()
        loop = Task { await self.run() }
    }

    /// Closes the channel and stops reconnecting (signed out).
    func stop() {
        loop?.cancel()
        loop = nil
        connected = false
    }

    // MARK: Internals

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }

    private func publish(_ event: ServerEvent) {
        for continuation in subscribers.values { continuation.yield(event) }
    }

    private func run() async {
        var delay = Self.firstRetry
        var parser = ServerSentEventParser()
        var stale: String?
        // Refusals in a row: only the first is retried at once, so a token the server keeps refusing
        // cannot spin.
        var refusals = 0
        let clock = ContinuousClock()
        while !Task.isCancelled {
            let opened = clock.now
            do {
                let token = try await token(stale)
                stale = nil
                let (bytes, response) = try await api.session.bytes(for: api.eventsRequest(token: token))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                refusals = status == 401 ? refusals + 1 : 0
                if status == 401 {
                    // The token ended or the server restarted: the next try signs in again.
                    stale = token
                    log.info("The events channel was refused (401); trying again with a new token")
                } else if status != 200 {
                    log.error("The events channel answered HTTP \(status)")
                } else {
                    connected = true
                    connections += 1
                    log.info("Events channel open")
                    parser.reset()
                    for try await byte in bytes {
                        for event in parser.feed(CollectionOfOne(byte)) {
                            publish(ServerEvent(event))
                        }
                    }
                    log.info("The server closed the events channel")
                }
            } catch is CancellationError {
                break
            } catch {
                if !Task.isCancelled { log.info("The events channel dropped: \(error.localizedDescription, privacy: .public)") }
            }
            connected = false
            if Task.isCancelled { break }
            if clock.now - opened >= Self.healthyAfter { delay = parser.retry ?? Self.firstRetry }
            // A refused token is replaced at once; anything else waits, a bit longer each time.
            if refusals != 1 {
                do { try await sleep(delay) } catch { break }
                delay = min(delay * 2, Self.longestRetry)
            }
        }
        connected = false
    }
}

extension JSONValue {
    /// The number inside as an integer, if this is a whole number.
    var intValue: Int? {
        if case .number(let value) = self, value.rounded() == value, abs(value) < 1e15 { return Int(value) }
        return nil
    }
}
