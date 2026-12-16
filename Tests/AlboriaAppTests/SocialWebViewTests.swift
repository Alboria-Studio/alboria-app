import WebKit
import XCTest
@testable import AlboriaApp

/// Loads the bundled placeholder page through the same wiring as the app and checks, end to end, the
/// scheme handler, the host object, both directions of the bridge and the Content Security Policy.
@MainActor
final class SocialWebViewTests: XCTestCase {
    private var bridge: SocialBridge!
    private var navigator: SocialWebView.Navigator!
    private var webView: ReleasingWebView!

    override func setUp() async throws {
        let identity = AppIdentity.current
        bridge = SocialBridge(identity: identity)
        navigator = SocialWebView.Navigator(identity: identity)
        webView = SocialWebView.makeWebView(identity: identity, bridge: bridge, page: "index.html",
                                            screen: "friends", dark: false, navigator: navigator)
        try await waitUntil("the page says it is ready") { self.bridge.pageReady }
    }

    override func tearDown() async throws {
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView = nil
        bridge = nil
        navigator = nil
    }

    func testPageIsServedFromTheAppOrigin() async throws {
        let origin = try await webView.evaluateJavaScript("location.origin") as? String
        XCTAssertEqual(origin, "alboria://app")
    }

    func testHostObjectCarriesTheShellConfiguration() async throws {
        let api = try await webView.evaluateJavaScript("window.alboriaHost.apiBase") as? String
        XCTAssertEqual(api, APIConfig.current.baseString)
        let replaced = try await webView.evaluateJavaScript(
            "window.alboriaHost = null; window.alboriaHost !== null") as? Bool
        XCTAssertEqual(replaced, true, "page code must not be able to replace the host object")
    }

    func testRequestFromThePageGetsTheShellsReply() async throws {
        let name = try await webView.callAsyncJavaScript(
            "return (await window.alboriaBridge.request('shellInfo')).bundleIdentifier",
            contentWorld: .page) as? String
        XCTAssertEqual(name, "org.alboria.app.dev")
    }

    func testTokenRequestIsRefusedWhileNobodyIsSignedIn() async throws {
        let message = try await webView.callAsyncJavaScript(
            "try { await window.alboriaHost.token(); return 'resolved' } catch (e) { return e.message }",
            contentWorld: .page) as? String
        XCTAssertEqual(message, "Not signed in")
    }

    func testTokenRequestIsAnsweredWithTheSignedInSessionsToken() async throws {
        let server = StubServer()
        server.on("/v1/auth/challenge", reply: .json(#"{"challenge":"\#(Data(repeating: 1, count: 32).base64EncodedString())"}"#))
        server.on("/v1/auth/session", reply: .json(#"{"token":"page-token","account_id":42,"expires_in":3600,"gamertag":"Carol","tag":42}"#))
        let keychain = KeychainStore(service: "org.alboria.app.dev.tests: bridge test", account: UUID().uuidString)
        defer { try? keychain.delete() }
        try keychain.write(JSONEncoder().encode(SessionStore.StoredCredential(seed: DeviceKey().seed)))
        let session = SessionStore(api: APIClient(baseURL: server.baseURL, session: server.session()), keychain: keychain,
                                   clientName: "alboria-app/0.1.0", language: "en", logSubsystem: "org.alboria.app.dev.tests",
                                   eventsChannel: false, sleep: { _ in throw CancellationError() })
        session.start()
        try await waitUntil("signed in") { session.state == .signedIn }

        let signedInBridge = SocialBridge(identity: .current, session: session)
        let signedInWebView = SocialWebView.makeWebView(identity: .current, bridge: signedInBridge, page: "index.html",
                                                        screen: "friends", dark: false, navigator: navigator)
        defer { signedInWebView.configuration.userContentController.removeAllScriptMessageHandlers() }
        try await waitUntil("the page says it is ready") { signedInBridge.pageReady }
        let token = try await signedInWebView.callAsyncJavaScript(
            "return await window.alboriaHost.token()", contentWorld: .page) as? String
        XCTAssertEqual(token, "page-token")
    }

    func testMessageFromTheShellReachesThePage() async throws {
        bridge.send(BridgeMessage(type: "ping"))
        bridge.send(BridgeMessage(type: "ping"))
        try await waitUntilJavaScript("document.getElementById('pings').textContent === '2'")
    }

    func testPolicyBlocksImagesFromOtherHosts() async throws {
        try await waitUntilJavaScript(
            "[...document.querySelectorAll('#csp li.ok')].some(li => li.textContent.includes('https://example.com'))")
    }

    // MARK: Helpers

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("Timed out waiting until \(what)"); return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func waitUntilJavaScript(_ expression: String, timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while try await webView.evaluateJavaScript(expression) as? Bool != true {
            if Date() > deadline { XCTFail("Timed out waiting until \(expression)"); return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
