import XCTest
@testable import AlboriaApp

/// The bridge's message format, in both directions.
final class BridgeMessageTests: XCTestCase {
    func testDecodesWhatAPagePosts() throws {
        // What WebKit hands over for postMessage({ type: "token", id: 3, payload: null }).
        let body: [String: Any] = ["type": "token", "id": NSNumber(value: 3), "payload": NSNull()]
        let message = try XCTUnwrap(BridgeMessage(postedBody: body))
        // A null payload and a missing one both mean "no payload".
        XCTAssertEqual(message, BridgeMessage(type: "token", id: 3, payload: nil))
    }

    func testDecodesNestedPayloads() throws {
        let body: [String: Any] = ["type": "openExternal", "payload": ["url": "https://alboria.org", "n": 2, "on": true]]
        let message = try XCTUnwrap(BridgeMessage(postedBody: body))
        XCTAssertEqual(message.payload?["url"]?.stringValue, "https://alboria.org")
        XCTAssertEqual(message.payload?["n"], .number(2))
        XCTAssertEqual(message.payload?["on"], .bool(true))
    }

    func testRejectsBodiesWithoutAType() {
        XCTAssertNil(BridgeMessage(postedBody: ["id": 1]))
        XCTAssertNil(BridgeMessage(postedBody: "ready"))
    }

    func testDeliveryScriptPassesJSONAsALiteral() throws {
        let message = BridgeMessage(type: "reply", id: 7, payload: .string("\"); alert(1); (\""))
        let script = try message.deliveryScript()
        XCTAssertTrue(script.hasPrefix("window.alboriaReceive && window.alboriaReceive({"))
        // The quote inside the payload stays escaped inside the JSON string.
        XCTAssertTrue(script.contains(#"\"); alert(1); (\""#))
    }

    func testJSONValueRoundTrip() throws {
        let value: JSONValue = .object(["a": .array([.null, .bool(false), .number(1.5), .string("x")])])
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: data), value)
    }
}
