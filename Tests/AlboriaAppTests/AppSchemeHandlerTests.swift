import XCTest
@testable import AlboriaApp

/// The scheme handler serves files from its root folder and nothing else.
final class AppSchemeHandlerTests: XCTestCase {
    private var root: URL!
    private var handler: AppSchemeHandler!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("<p>hi</p>".utf8).write(to: root.appendingPathComponent("index.html"))
        try Data("export {}".utf8).write(to: root.appendingPathComponent("assets/app.js"))
        // A file next to the root, which must never be reachable.
        try Data("secret".utf8).write(to: root.deletingLastPathComponent().appendingPathComponent("outside-\(root.lastPathComponent).txt"))
        handler = AppSchemeHandler(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testServesFilesUnderTheRoot() throws {
        let file = try XCTUnwrap(handler.fileURL(for: URL(string: "alboria://app/assets/app.js")!))
        XCTAssertEqual(file.lastPathComponent, "app.js")
    }

    func testDirectoryAndRootServeIndex() throws {
        XCTAssertEqual(handler.fileURL(for: URL(string: "alboria://app/")!)?.lastPathComponent, "index.html")
        XCTAssertEqual(handler.fileURL(for: URL(string: "alboria://app")!)?.lastPathComponent, "index.html")
    }

    func testRefusesPathsThatLeaveTheRoot() {
        let name = "outside-\(root.lastPathComponent).txt"
        XCTAssertNil(handler.fileURL(for: URL(string: "alboria://app/../\(name)")!))
        XCTAssertNil(handler.fileURL(for: URL(string: "alboria://app/assets/../../\(name)")!))
        XCTAssertNil(handler.fileURL(for: URL(string: "alboria://app/%2e%2e/\(name)")!))
    }

    func testRefusesSymbolicLinksPointingOutside() throws {
        let link = root.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.deletingLastPathComponent())
        XCTAssertNil(handler.fileURL(for: URL(string: "alboria://app/escape/outside-\(root.lastPathComponent).txt")!))
    }

    func testRefusesOtherHostsAndSchemes() {
        XCTAssertNil(handler.fileURL(for: URL(string: "alboria://other/index.html")!))
        XCTAssertNil(handler.fileURL(for: URL(string: "https://app/index.html")!))
    }

    func testResponseCarriesTypeAndPolicy() {
        let (response, body) = handler.response(for: URL(string: "alboria://app/assets/app.js")!)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "export {}")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "text/javascript; charset=utf-8")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Security-Policy"), handler.contentSecurityPolicy)
    }

    func testMissingFileIsNotFound() {
        let (response, _) = handler.response(for: URL(string: "alboria://app/missing.css")!)
        XCTAssertEqual(response.statusCode, 404)
        XCTAssertNotNil(response.value(forHTTPHeaderField: "Content-Security-Policy"))
    }

    func testPolicyAllowsAlboriaImagesAndNoInlineScripts() {
        let policy = handler.contentSecurityPolicy
        XCTAssertTrue(policy.contains("img-src 'self' data: https://alboria.org"))
        XCTAssertTrue(policy.contains("script-src 'self'"))
        XCTAssertFalse(policy.contains("unsafe-eval"))
        XCTAssertTrue(policy.hasPrefix("default-src 'none'"))
    }

    func testPolicySendsRequestsOnlyToTheInstallsAPI() {
        XCTAssertTrue(AppSchemeHandler.contentSecurityPolicy(apiOrigin: "https://api.alboria.org")
            .contains("connect-src 'self' https://api.alboria.org;"))
        XCTAssertTrue(AppSchemeHandler(root: root, apiOrigin: "http://127.0.0.1:8080").contentSecurityPolicy
            .contains("connect-src 'self' http://127.0.0.1:8080;"))
        XCTAssertTrue(handler.contentSecurityPolicy.contains("connect-src 'self' \(APIConfig.current.origin);"))
    }
}
