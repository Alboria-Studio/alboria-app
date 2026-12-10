import XCTest
@testable import AlboriaApp

/// The API client against a stub server, and where the API is for each install.
final class APIClientTests: XCTestCase {
    private var server: StubServer!
    private var client: APIClient!

    private struct Ping: Encodable, Sendable { var publicKey: String; var titleId: String; var missing: String? }
    private struct Pong: Decodable, Equatable, Sendable { var expiresIn: Int; var devCode: String? }

    override func setUp() {
        server = StubServer()
        client = APIClient(baseURL: server.baseURL, session: server.session())
    }

    func testPostsSnakeCaseJSONWithTheBearerTokenAndDecodesTheAnswer() async throws {
        server.on("/v1/ping", reply: .json(#"{"expires_in": 600, "dev_code": "123456"}"#))
        let answer: Pong = try await client.post("/v1/ping", body: Ping(publicKey: "k", titleId: "A1B0A990"), token: "tok")
        XCTAssertEqual(answer, Pong(expiresIn: 600, devCode: "123456"))
        let request = try XCTUnwrap(server.received("/v1/ping").first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.authorization, "Bearer tok")
        XCTAssertEqual(request.body, ["public_key": .string("k"), "title_id": .string("A1B0A990")],
                       "nil fields are left out")
    }

    func testRequestsWithoutATokenCarryNoAuthorization() async throws {
        server.on("/v1/ping", reply: .json("{}"))
        let _: EmptyAnswer = try await client.post("/v1/ping", body: Ping(publicKey: "k", titleId: "t"))
        XCTAssertNil(server.received("/v1/ping").first?.authorization)
    }

    func test401OnASignedInRequestIsSessionLost() async {
        server.on("/v1/account", reply: .json(#"{"error":"not_signed_in","message":"Sign in first"}"#, status: 401))
        let client = self.client!
        let error = await failure { let _: EmptyAnswer = try await client.post("/v1/account", body: [String: String](), token: "old") }
        XCTAssertEqual(error?.kind, .sessionLost)
        XCTAssertEqual(error?.code, "not_signed_in")
    }

    func test401WithoutATokenIsARefusalWithItsDetails() async {
        server.on("/v1/account/verify", reply: .json(#"{"error":"bad_code","message":"The code is not right","attempts_left":2}"#, status: 401))
        let client = self.client!
        let error = await failure { let _: EmptyAnswer = try await client.post("/v1/account/verify", body: [String: String]()) }
        XCTAssertEqual(error?.kind, .refused)
        XCTAssertEqual(error?.code, "bad_code")
        XCTAssertEqual(error?.attemptsLeft, 2)
    }

    func test429IsRateLimitedWithItsWait() async {
        server.on("/v1/account/code", reply: .json(#"{"error":"too_many_requests","message":"Wait","retry_in":42}"#, status: 429))
        let client = self.client!
        let error = await failure { let _: EmptyAnswer = try await client.post("/v1/account/code", body: [String: String]()) }
        XCTAssertEqual(error?.kind, .rateLimited)
        XCTAssertEqual(error?.retryIn, 42)
    }

    func testAnErrorPageThatIsNotJSONIsUnreachable() async {
        server.on("/v1/status", reply: StubServer.Reply(status: 502, chunks: [Data("<html>Bad gateway</html>".utf8)]))
        let client = self.client!
        let error = await failure { let _: EmptyAnswer = try await client.post("/v1/status", body: [String: String]()) }
        XCTAssertEqual(error?.kind, .unreachable)
        XCTAssertEqual(error?.status, 0)
    }

    func testNoAnswerIsUnreachable() async {
        let nowhere = APIClient(baseURL: URL(string: "https://no-such-stub.test")!, session: server.session())
        let error = await failure { let _: EmptyAnswer = try await nowhere.post("/v1/status", body: [String: String]()) }
        XCTAssertEqual(error?.kind, .unreachable)
    }

    func testASuccessWithAnotherShapeIsABadAnswer() async {
        server.on("/v1/ping", reply: .json(#"{"something":"else"}"#))
        let client = self.client!
        let error = await failure { let _: Pong = try await client.post("/v1/ping", body: [String: String]()) }
        XCTAssertEqual(error?.kind, .badAnswer)
    }

    func testEventsRequestAsksForAStreamWithTheToken() {
        let request = client.eventsRequest(token: "tok")
        XCTAssertEqual(request.url?.absoluteString, server.baseURL.absoluteString + "/v1/events")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    // MARK: APIConfig

    func testThePublishedAppAlwaysUsesTheProductionServer() {
        let defaults = UserDefaults(suiteName: "api-config-\(UUID())")!
        defaults.set("http://127.0.0.1:9999", forKey: APIConfig.defaultsKey)
        let config = APIConfig.resolve(isDev: false, environment: [APIConfig.environmentKey: "http://evil.test"], defaults: defaults)
        XCTAssertEqual(config.baseURL, APIConfig.publishedBaseURL)
        XCTAssertEqual(config.origin, "https://api.alboria.org")
    }

    func testTheDEVInstallUsesTheLocalServerUnlessOverridden() {
        let defaults = UserDefaults(suiteName: "api-config-\(UUID())")!
        XCTAssertEqual(APIConfig.resolve(isDev: true, environment: [:], defaults: defaults).baseURL, APIConfig.localBaseURL)
        XCTAssertEqual(APIConfig.resolve(isDev: true, environment: [:], defaults: defaults).origin, "http://127.0.0.1:8080")

        defaults.set("https://api.alboria.org/", forKey: APIConfig.defaultsKey)
        XCTAssertEqual(APIConfig.resolve(isDev: true, environment: [:], defaults: defaults).baseString, "https://api.alboria.org")

        // The environment wins over the user default.
        let fromEnvironment = APIConfig.resolve(isDev: true, environment: [APIConfig.environmentKey: "http://192.168.1.5:8080"],
                                                defaults: defaults)
        XCTAssertEqual(fromEnvironment.baseString, "http://192.168.1.5:8080")
    }

    func testOverridesThatAreNotAServerAddressAreIgnored() {
        XCTAssertNil(APIConfig.url(from: "ftp://example.test"))
        XCTAssertNil(APIConfig.url(from: "https://example.test/v1"))
        XCTAssertNil(APIConfig.url(from: "not a url"))
        XCTAssertNil(APIConfig.url(from: "  "))
        XCTAssertEqual(APIConfig.url(from: " http://localhost:8080// ")?.absoluteString, "http://localhost:8080")
    }

    // MARK: Helpers

    private func failure(_ body: @escaping @Sendable () async throws -> Void) async -> APIError? {
        do {
            try await body()
            XCTFail("The request succeeded")
            return nil
        } catch let error as APIError {
            return error
        } catch {
            XCTFail("Not an APIError: \(error)")
            return nil
        }
    }
}
