import Foundation

/// One message across the bridge between the native shell and a web view, in either direction.
///
/// Web to native: `window.webkit.messageHandlers.alboria.postMessage({ type, id?, payload? })`.
/// Native to web: `window.alboriaReceive({ type, id?, payload? })`.
///
/// A request that expects an answer carries an `id`; the answer comes back with type `reply` (or
/// `error`) and the same `id`. Messages are plain JSON in both directions so that the contract can
/// be written down, versioned and tested without a web view.
struct BridgeMessage: Codable, Equatable, Sendable {
    var type: String
    var id: Int?
    var payload: JSONValue?

    init(type: String, id: Int? = nil, payload: JSONValue? = nil) {
        self.type = type
        self.id = id
        self.payload = payload
    }

    /// Decodes what a page posted. WebKit hands the body over as Foundation objects (dictionaries,
    /// arrays, strings, NSNumber), so it goes through JSONSerialization first.
    init?(postedBody body: Any) {
        guard JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body),
              let message = try? JSONDecoder().decode(BridgeMessage.self, from: data) else { return nil }
        self = message
    }

    /// The JavaScript that delivers this message to the page. JSON is a valid JavaScript expression,
    /// so the encoded message is passed as a literal and nothing in it is ever evaluated as code.
    func deliveryScript() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let json = String(data: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(self, .init(codingPath: [], debugDescription: "Not UTF-8"))
        }
        return "window.alboriaReceive && window.alboriaReceive(\(json));"
    }
}
