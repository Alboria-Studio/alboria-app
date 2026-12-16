import Foundation
import Synchronization
@testable import AlboriaApp

/// A fake Alboria server for the tests: URLSession requests to its host never leave the process
/// (StubURLProtocol answers them), each path answers what the test registered, and every request is
/// recorded. Each server has a host of its own, so tests never see each other's requests.
final class StubServer: Sendable {
    /// One answer: status, body, and how the body arrives.
    struct Reply: Sendable {
        var status = 200
        /// The body, sent as these chunks in order (one chunk for an ordinary answer).
        var chunks: [Data] = []
        /// Keeps the response open after the chunks, as an events channel does, until the client
        /// closes it.
        var keepOpen = false
        /// When set, the answer waits (off the loading thread, so other requests go on) until the
        /// test signals it: something can then happen while this request is under way.
        var heldUntil: DispatchSemaphore?

        static func json(_ text: String, status: Int = 200) -> Reply {
            Reply(status: status, chunks: [Data(text.utf8)])
        }
    }

    /// A request as the server received it.
    struct Received: Sendable {
        var method: String
        var path: String
        var authorization: String?
        var accept: String?
        var body: [String: JSONValue]
    }

    typealias Handler = @Sendable (Received) -> Reply

    let host = "stub-\(UUID().uuidString.lowercased()).test"
    var baseURL: URL { URL(string: "https://\(host)")! }

    private let state = Mutex<(handlers: [String: Handler], received: [Received])>(([:], []))

    init() {
        StubURLProtocol.servers.withLock { $0[host] = self }
    }

    /// Answers every request to `path` with `handler`'s reply.
    func on(_ path: String, _ handler: @escaping Handler) {
        state.withLock { $0.handlers[path] = handler }
    }

    /// Answers every request to `path` with `reply`.
    func on(_ path: String, reply: Reply) {
        on(path) { _ in reply }
    }

    /// The requests received so far, oldest first; only those to `path` when it is given.
    func received(_ path: String? = nil) -> [Received] {
        state.withLock { state in state.received.filter { path == nil || $0.path == path } }
    }

    /// A URLSession whose requests this server (and every other StubServer) answers.
    func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// Records `request` and finds its reply; 404 with the server's JSON when no handler matches.
    fileprivate func reply(to request: Received) -> Reply {
        let handler = state.withLock { state -> Handler? in
            state.received.append(request)
            return state.handlers[request.path]
        }
        return handler?(request) ?? .json(#"{"error":"not_found","message":"No such endpoint"}"#, status: 404)
    }
}

/// Answers the requests of StubServer sessions in the process.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    static let servers = Mutex<[String: StubServer]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(),
              let server = Self.servers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let body = Self.bodyData(of: request)
        let object = (try? JSONDecoder().decode([String: JSONValue].self, from: body)) ?? [:]
        let received = StubServer.Received(method: request.httpMethod ?? "GET", path: url.path(),
                                           authorization: request.value(forHTTPHeaderField: "Authorization"),
                                           accept: request.value(forHTTPHeaderField: "Accept"), body: object)
        let reply = server.reply(to: received)
        guard let gate = reply.heldUntil else {
            deliver(reply, for: url)
            return
        }
        DispatchQueue.global().async { [self] in
            gate.wait()
            deliver(reply, for: url)
        }
    }

    private func deliver(_ reply: StubServer.Reply, for url: URL) {
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": reply.keepOpen ? "text/event-stream" : "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in reply.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        if !reply.keepOpen {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    /// URLSession hands a request's body to the protocol as a stream.
    private static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// Records the waits a store or stream asks for, and by default ends them at once with an error,
/// so no timer fires during a test unless the test lets it (`let`).
final class SleepRecorder: Sendable {
    private let state = Mutex<(waits: [Duration], allowed: Int)>(([], 0))

    /// The waits asked for so far.
    var waits: [Duration] { state.withLock { $0.waits } }

    /// Lets the next `count` waits finish (at once) instead of being cancelled.
    func allow(_ count: Int) {
        state.withLock { $0.allowed += count }
    }

    var sleeper: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            let allowed = state.withLock { state -> Bool in
                state.waits.append(duration)
                guard state.allowed > 0 else { return false }
                state.allowed -= 1
                return true
            }
            if !allowed { throw CancellationError() }
            await Task.yield()
        }
    }
}

/// Waits until `condition` holds, failing the test after `timeout` seconds.
@MainActor
func eventually(_ what: String, timeout: TimeInterval = 5, _ condition: () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while await !condition() {
        if Date() > deadline { throw WaitTimeout(what: what) }
        try await Task.sleep(for: .milliseconds(20))
    }
}

struct WaitTimeout: Error, CustomStringConvertible {
    let what: String
    var description: String { "Timed out waiting until \(what)" }
}
