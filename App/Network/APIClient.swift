import Foundation

/// A request to the Alboria API that did not succeed.
///
/// The server answers every failure with JSON `{ error, message, ...extra }` (alboria-server
/// src/api.ts, its error handler); `code` is that `error`, such as `bad_code` or `no_account`.
struct APIError: Error, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// No answer, or an answer that is not the server's JSON (a proxy's error page).
        case unreachable
        /// A signed-in request answered 401: the token is unknown or expired (the server keeps tokens
        /// in memory, so a restart ends them too). Signing in again with the device key fixes it.
        case sessionLost
        /// 429: too many requests; `retryIn` says how long to wait when the server knows.
        case rateLimited
        /// Any other refusal the server explained with its error code.
        case refused
        /// A successful status whose body is not the answer expected.
        case badAnswer
    }

    var kind: Kind
    /// The HTTP status; 0 when the server could not be reached.
    var status: Int
    /// The server's error code, or `unreachable`, `bad_answer` or `not_signed_in` for local failures.
    var code: String
    /// The server's message (English), for logs and as the fallback text shown to the player.
    var message: String
    /// `bad_code`: guesses left before a new code is needed.
    var attemptsLeft: Int?
    /// `too_many_requests` and a few others: seconds to wait before trying again.
    var retryIn: Int?

    static func unreachable(_ message: String) -> APIError {
        APIError(kind: .unreachable, status: 0, code: "unreachable", message: message)
    }

    static func badAnswer(_ message: String) -> APIError {
        APIError(kind: .badAnswer, status: 0, code: "bad_answer", message: message)
    }

    /// Raised without a request when there is no device key to sign in with.
    static let notSignedIn = APIError(kind: .refused, status: 0, code: "not_signed_in", message: "Not signed in")
}

/// Talks JSON to the Alboria API over URLSession.
///
/// Every request is a POST with a JSON body, except the few GETs (the events channel is opened by
/// EventStream with `eventsRequest`). Bodies are encoded with snake_case keys and answers decoded
/// from them, as the server writes its fields (`public_key`, `expires_in`). A signed-in request
/// carries `Authorization: Bearer <token>`.
final class APIClient: Sendable {
    /// Seconds a request may take before it counts as the server being unreachable.
    static let requestTimeout: TimeInterval = 20

    let baseURL: URL
    let session: URLSession

    /// - Parameter session: by default an ephemeral one: the API needs no cookies and no cache.
    init(baseURL: URL, session: URLSession = APIClient.makeSession()) {
        self.baseURL = baseURL
        self.session = session
    }

    /// An ephemeral session: nothing written to disk, no cookies (a program signs in with its token,
    /// never with the website's cookie).
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }

    /// POSTs `body` to `path` (such as `/v1/auth/challenge`) and decodes the answer.
    func post<Body: Encodable, Answer: Decodable>(_ path: String, body: Body, token: String? = nil,
                                                  as answer: Answer.Type = Answer.self) async throws(APIError) -> Answer {
        let data: Data
        do {
            data = try Self.encoder.encode(body)
        } catch {
            throw APIError.badAnswer("The request could not be encoded: \(error)")
        }
        return try await send(request(path, method: "POST", body: data, token: token), signedIn: token != nil)
    }

    /// GETs `path` and decodes the answer.
    func get<Answer: Decodable>(_ path: String, token: String? = nil,
                                as answer: Answer.Type = Answer.self) async throws(APIError) -> Answer {
        try await send(request(path, method: "GET", body: nil, token: token), signedIn: token != nil)
    }

    /// The request that opens the events channel (`GET /v1/events`), which never times out on its
    /// own: the server keeps it open and writes a comment every 25 seconds.
    func eventsRequest(token: String) -> URLRequest {
        var request = request("/v1/events", method: "GET", body: nil, token: token)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = .infinity
        return request
    }

    // MARK: Internals

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private func request(_ path: String, method: String, body: Data?, token: String?) -> URLRequest {
        var request = URLRequest(url: URL(string: baseURL.absoluteString + path)!, timeoutInterval: Self.requestTimeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func send<Answer: Decodable>(_ request: URLRequest, signedIn: Bool) async throws(APIError) -> Answer {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.unreachable("Not an HTTP answer")
        }
        if let error = Self.error(status: http.statusCode, body: data, signedIn: signedIn) {
            throw error
        }
        do {
            return try Self.decoder.decode(Answer.self, from: data)
        } catch {
            throw APIError.badAnswer("The answer to \(request.url?.path() ?? "?") is not what was expected: \(error)")
        }
    }

    /// The error an answer stands for, or nil for a success (2xx).
    ///
    /// A failure without the server's JSON came from something on the way (a proxy, a captive
    /// portal), which for the app is the same as no answer.
    static func error(status: Int, body: Data, signedIn: Bool) -> APIError? {
        guard !(200..<300).contains(status) else { return nil }
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return .unreachable("HTTP \(status) without JSON")
        }
        let code = object["error"] as? String ?? "failed"
        let kind: APIError.Kind = switch status {
        case 401 where signedIn: .sessionLost
        case 429: .rateLimited
        default: .refused
        }
        return APIError(kind: kind, status: status, code: code,
                        message: object["message"] as? String ?? "HTTP \(status)",
                        attemptsLeft: (object["attempts_left"] as? NSNumber)?.intValue,
                        retryIn: (object["retry_in"] as? NSNumber)?.intValue)
    }
}

/// An answer whose fields are not needed (such as `{}`).
struct EmptyAnswer: Decodable, Equatable, Sendable {}
