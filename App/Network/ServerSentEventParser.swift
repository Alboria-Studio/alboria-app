import Foundation

/// One event of a Server-Sent Events stream: its name (`message` when the server gave none), its
/// data (the `data` lines joined with newlines) and the last event ID seen.
struct ServerSentEvent: Equatable, Sendable {
    var name: String
    var data: String
    var lastEventID: String
}

/// Splits a Server-Sent Events stream into events, as the WHATWG HTML standard reads one
/// ("Server-sent events", interpreting an event stream):
///
/// - lines end with LF, CRLF or CR, and bytes may arrive split anywhere, even inside a UTF-8
///   character or between the CR and LF of one line ending: an unfinished line waits for more;
/// - a line starting with `:` is a comment (alboria-server writes `: open` once and `: ping` every
///   25 seconds to keep proxies from closing the channel);
/// - `event`, `data`, `id` and `retry` are fields, one optional space after the colon is dropped,
///   and unknown fields are ignored;
/// - an empty line dispatches the event, unless it has no data;
/// - a byte order mark at the very start is skipped.
struct ServerSentEventParser: Sendable {
    /// The reconnection time the stream asked for (`retry: <milliseconds>`), if any.
    private(set) var retry: Duration?
    /// Comment lines read so far.
    private(set) var comments = 0

    private var line: [UInt8] = []
    private var afterCR = false
    private var atStart = true
    private var eventName = ""
    private var data = ""
    private var hasData = false
    private var lastEventID = ""

    /// Reads more bytes of the stream and returns the events they complete, in order.
    mutating func feed<Bytes: Sequence>(_ bytes: Bytes) -> [ServerSentEvent] where Bytes.Element == UInt8 {
        var events: [ServerSentEvent] = []
        for byte in bytes {
            if afterCR {
                afterCR = false
                // The LF of a CRLF: the line already ended at the CR.
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0D:
                afterCR = true
                endLine(into: &events)
            case 0x0A:
                endLine(into: &events)
            default:
                line.append(byte)
            }
        }
        return events
    }

    /// Forgets everything read, for a new connection. The last event ID and the reconnection time
    /// survive, as the standard keeps them across reconnections.
    mutating func reset() {
        line = []
        afterCR = false
        atStart = true
        eventName = ""
        data = ""
        hasData = false
    }

    private mutating func endLine(into events: inout [ServerSentEvent]) {
        var bytes = line
        line = []
        if atStart {
            atStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        }
        if bytes.isEmpty {
            dispatch(into: &events)
            return
        }
        if bytes.first == UInt8(ascii: ":") {
            comments += 1
            return
        }
        let text = String(decoding: bytes, as: UTF8.self)
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(text)
            value = ""
        }
        switch field {
        case "event":
            eventName = String(value)
        case "data":
            if hasData { data += "\n" }
            data += value
            hasData = true
        case "id":
            // An ID with a NUL is ignored, as the standard says.
            if !value.contains("\0") { lastEventID = String(value) }
        case "retry":
            if !value.isEmpty, value.allSatisfy(\.isASCIIDigit), let milliseconds = Int(value) {
                retry = .milliseconds(milliseconds)
            }
        default:
            break
        }
    }

    private mutating func dispatch(into events: inout [ServerSentEvent]) {
        defer {
            eventName = ""
            data = ""
            hasData = false
        }
        guard hasData else { return }
        events.append(ServerSentEvent(name: eventName.isEmpty ? "message" : eventName, data: data, lastEventID: lastEventID))
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
