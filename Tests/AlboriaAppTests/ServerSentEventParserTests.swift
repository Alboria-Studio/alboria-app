import XCTest
@testable import AlboriaApp

/// The Server-Sent Events parser, on what alboria-server writes and on the edge cases of the format.
final class ServerSentEventParserTests: XCTestCase {
    /// What the server writes when a channel opens and a friend comes online, with a ping between.
    private let serverStream = """
        : open

        event: presence
        data: {"id":7,"presence":{"status":"online","clients":["alboria-app"]}}

        : ping

        event: friends
        data: {}


        """

    func testReadsTheServersStreamInOneChunk() {
        var parser = ServerSentEventParser()
        let events = parser.feed(Data(serverStream.utf8))
        XCTAssertEqual(events.map(\.name), ["presence", "friends"])
        XCTAssertEqual(events.last?.data, "{}")
        XCTAssertEqual(parser.comments, 2)
    }

    func testReadsTheSameEventsWhateverTheChunks() {
        let bytes = Array(serverStream.utf8)
        var whole = ServerSentEventParser()
        let expected = whole.feed(bytes)
        for size in [1, 2, 3, 7, 13] {
            var parser = ServerSentEventParser()
            var events: [ServerSentEvent] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                events += parser.feed(bytes[start..<min(start + size, bytes.count)])
            }
            XCTAssertEqual(events, expected, "chunks of \(size) bytes")
        }
    }

    func testKeepsAUTF8CharacterSplitAcrossChunks() {
        var parser = ServerSentEventParser()
        let bytes = Array("event: friend_request\ndata: {\"name\":\"Zoë\"}\n\n".utf8)
        let split = bytes.firstIndex(of: 0xC3)! + 1
        XCTAssertTrue(parser.feed(bytes[..<split]).isEmpty)
        XCTAssertEqual(parser.feed(bytes[split...]).first?.data, #"{"name":"Zoë"}"#)
    }

    func testJoinsMultiLineData() {
        var parser = ServerSentEventParser()
        let events = parser.feed(Data("data: first\ndata:second\ndata\ndata:  indented\n\n".utf8))
        XCTAssertEqual(events, [ServerSentEvent(name: "message", data: "first\nsecond\n\n indented", lastEventID: "")])
    }

    func testAcceptsCRLFAndCRLineEndingsEvenSplitBetweenChunks() {
        var parser = ServerSentEventParser()
        XCTAssertTrue(parser.feed(Data("event: a\r\ndata: 1\r".utf8)).isEmpty)
        // The LF that ends this chunk's first CRLF arrives with the next chunk.
        let first = parser.feed(Data("\n\r\n".utf8))
        XCTAssertEqual(first.map(\.name), ["a"])
        let second = parser.feed(Data("event: b\rdata: 2\r\r".utf8))
        XCTAssertEqual(second.map(\.data), ["2"])
    }

    func testAnEventWithoutDataIsNotDispatchedAndItsNameDoesNotLeak() {
        var parser = ServerSentEventParser()
        XCTAssertTrue(parser.feed(Data("event: lonely\n\n".utf8)).isEmpty)
        XCTAssertEqual(parser.feed(Data("data: x\n\n".utf8)).first?.name, "message")
    }

    func testReadsRetryAndIDAndIgnoresOtherFields() {
        var parser = ServerSentEventParser()
        let events = parser.feed(Data("retry: 5000\nid: 42\nfoo: bar\nretry: soon\ndata: x\n\n".utf8))
        XCTAssertEqual(parser.retry, .milliseconds(5000), "a retry that is not a number is ignored")
        XCTAssertEqual(events.first?.lastEventID, "42")
        // The ID carries over to later events until another one comes.
        XCTAssertEqual(parser.feed(Data("data: y\n\n".utf8)).first?.lastEventID, "42")
    }

    func testSkipsAByteOrderMarkAtTheStart() {
        var parser = ServerSentEventParser()
        let events = parser.feed([0xEF, 0xBB, 0xBF] + Array("data: x\n\n".utf8))
        XCTAssertEqual(events.first?.data, "x")
    }

    func testResetForgetsAHalfReadEvent() {
        var parser = ServerSentEventParser()
        _ = parser.feed(Data("event: half\ndata: lost".utf8))
        parser.reset()
        XCTAssertEqual(parser.feed(Data("data: new\n\n".utf8)), [ServerSentEvent(name: "message", data: "new", lastEventID: "")])
    }

    // MARK: Typed events

    func testTypesTheServersEvents() {
        func typed(_ name: String, _ data: String) -> ServerEvent {
            ServerEvent(ServerSentEvent(name: name, data: data, lastEventID: ""))
        }
        XCTAssertEqual(typed("presence", #"{"id":7,"presence":{"status":"online"}}"#),
                       .presence(accountID: 7, presence: .object(["status": .string("online")])))
        XCTAssertEqual(typed("friends", "{}"), .friends)
        XCTAssertEqual(typed("friend_request", #"{"id":3,"name":"Ana#12"}"#), .friendRequest(accountID: 3, name: "Ana#12"))
        XCTAssertEqual(typed("invitation_gone", #"{"id":"abc"}"#), .invitationGone(id: "abc"))
        XCTAssertEqual(typed("party", #"{"removed":"kicked"}"#), .party(.object(["removed": .string("kicked")])))
        if case .invitation(let data) = typed("invitation", #"{"id":"i1","from":{"id":2,"name":"B#1"}}"#) {
            XCTAssertEqual(data["id"]?.stringValue, "i1")
        } else {
            XCTFail("not an invitation")
        }
    }

    func testUnknownOrMalformedEventsComeThroughAsOther() {
        XCTAssertEqual(ServerEvent(ServerSentEvent(name: "match_tickets", data: #"{"match":"m1"}"#, lastEventID: "")),
                       .other(name: "match_tickets", data: .object(["match": .string("m1")])))
        XCTAssertEqual(ServerEvent(ServerSentEvent(name: "presence", data: "not json", lastEventID: "")),
                       .other(name: "presence", data: .null))
    }
}
