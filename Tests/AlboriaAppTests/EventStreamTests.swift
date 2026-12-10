import OSLog
import Synchronization
import XCTest
@testable import AlboriaApp

/// The events channel against a stub server: events reach subscribers, a dropped channel is opened
/// again after a wait, and a refused token is replaced.
@MainActor
final class EventStreamTests: XCTestCase {
    private var server: StubServer!
    private var sleeps: SleepRecorder!
    private let log = Logger(subsystem: "org.alboria.app.dev.tests", category: "events")

    override func setUp() async throws {
        server = StubServer()
        sleeps = SleepRecorder()
    }

    private func makeStream(tokens: @escaping @Sendable (String?) -> String) -> EventStream {
        EventStream(api: APIClient(baseURL: server.baseURL, session: server.session()), log: log,
                    sleep: sleeps.sleeper) { stale in tokens(stale) }
    }

    func testDeliversEventsToSubscribersAndOpensWithTheToken() async throws {
        server.on("/v1/events", reply: StubServer.Reply(chunks: [
            Data(": open\n\nevent: friend_request\ndata: {\"id\":3,".utf8),
            Data("\"name\":\"Ana#12\"}\n\nevent: friends\ndata: {}\n\n".utf8),
        ], keepOpen: true))
        let stream = makeStream { _ in "tok" }
        let events = await stream.subscribe()
        await stream.start()

        var received: [ServerEvent] = []
        for await event in events {
            received.append(event)
            if received.count == 2 { break }
        }
        XCTAssertEqual(received, [.friendRequest(accountID: 3, name: "Ana#12"), .friends])
        let connected = await stream.connected
        XCTAssertTrue(connected)
        XCTAssertEqual(server.received("/v1/events").first?.authorization, "Bearer tok")
        XCTAssertEqual(server.received("/v1/events").first?.accept, "text/event-stream")
        await stream.stop()
    }

    func testOpensTheChannelAgainAfterItDropsWaitingLongerEachTime() async throws {
        // Each channel closes at once, as the server does when a token ends.
        server.on("/v1/events", reply: StubServer.Reply(chunks: [Data("event: friends\ndata: {}\n\n".utf8)]))
        sleeps.allow(2)
        let stream = makeStream { _ in "tok" }
        await stream.start()
        try await eventually("three channels were opened") { self.server.received("/v1/events").count == 3 }
        try await eventually("the third drop asked for a wait") { self.sleeps.waits.count == 3 }
        XCTAssertEqual(sleeps.waits, [.seconds(2), .seconds(4), .seconds(8)])
        await stream.stop()
    }

    func testARefusedTokenIsReplacedAtOnce() async throws {
        let asked = Mutex<[String?]>([])
        server.on("/v1/events") { request in
            request.authorization == "Bearer old"
                ? .json(#"{"error":"not_signed_in","message":"Sign in first"}"#, status: 401)
                : StubServer.Reply(chunks: [Data(": open\n\n".utf8)], keepOpen: true)
        }
        let stream = makeStream { stale in
            asked.withLock { $0.append(stale) }
            return stale == nil ? "old" : "new"
        }
        await stream.start()
        try await eventually("the channel opened with the new token") { await stream.connected }
        XCTAssertEqual(asked.withLock { $0 }, [nil, "old"])
        XCTAssertEqual(server.received("/v1/events").map(\.authorization), ["Bearer old", "Bearer new"])
        XCTAssertTrue(sleeps.waits.isEmpty, "a refused token is replaced without waiting")
        await stream.stop()
    }

    func testStopEndsTheChannel() async throws {
        server.on("/v1/events", reply: StubServer.Reply(chunks: [Data(": open\n\n".utf8)], keepOpen: true))
        let stream = makeStream { _ in "tok" }
        await stream.start()
        try await eventually("the channel opened") { await stream.connected }
        await stream.stop()
        let connected = await stream.connected
        XCTAssertFalse(connected)
        XCTAssertEqual(server.received("/v1/events").count, 1)
    }
}
