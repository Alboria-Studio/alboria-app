import XCTest
@testable import AlboriaApp

/// `result.json` has the contract's shape and is replaced atomically.
final class HandoverResultTests: XCTestCase {
    private var fixture: HandoverFixture!

    override func setUpWithError() throws {
        fixture = try HandoverFixture()
    }

    override func tearDown() {
        fixture.remove()
    }

    private func object(_ result: HandoverResult) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: try result.encoded()) as! [String: Any]
    }

    func testDoneHasTheContractsShape() throws {
        let json = try object(.done(appVersion: "1.0.0", signedIn: true, skippedSettings: ["ui_language"]))
        XCTAssertEqual(Set(json.keys), ["format", "step", "status", "app_version", "signed_in", "skipped_settings", "error"])
        XCTAssertEqual(json["format"] as? Int, 1)
        XCTAssertEqual(json["step"] as? String, "app")
        XCTAssertEqual(json["status"] as? String, "done")
        XCTAssertEqual(json["app_version"] as? String, "1.0.0")
        XCTAssertEqual(json["signed_in"] as? Bool, true)
        XCTAssertEqual(json["skipped_settings"] as? [String], ["ui_language"])
        XCTAssertTrue(json["error"] is NSNull, "error is written as null")
    }

    func testFailedCarriesAStableCodeAndAMessage() throws {
        let json = try object(.failed(.exportInvalid, "The export's format 2 is not supported", appVersion: "1.0.0"))
        XCTAssertEqual(json["status"] as? String, "failed")
        XCTAssertEqual(json["signed_in"] as? Bool, false)
        let error = try XCTUnwrap(json["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "export_invalid")
        XCTAssertEqual(error["message"] as? String, "The export's format 2 is not supported")
        XCTAssertEqual(HandoverResult.ErrorCode.signInFailed.rawValue, "sign_in_failed")
    }

    func testCancelled() throws {
        let json = try object(.cancelled(appVersion: "1.0.0", skippedSettings: []))
        XCTAssertEqual(json["status"] as? String, "cancelled")
        XCTAssertEqual(json["signed_in"] as? Bool, false)
        XCTAssertTrue(json["error"] is NSNull)
    }

    func testRoundTrips() throws {
        let result = HandoverResult.failed(.signInFailed, "offline", appVersion: "1.0.0", skippedSettings: ["testing_builds"])
        XCTAssertEqual(try JSONDecoder().decode(HandoverResult.self, from: try result.encoded()), result)
    }

    func testTheAtomicWriteReplacesTheFileAndLeavesNoTemporaryFile() throws {
        let url = fixture.launcher.resultFile
        try AtomicFile.write(try HandoverResult.cancelled(appVersion: "1", skippedSettings: []).encoded(), to: url)
        try AtomicFile.write(try HandoverResult.done(appVersion: "1", signedIn: false, skippedSettings: []).encoded(), to: url)
        XCTAssertEqual(fixture.result()?.status, .done)
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.launcher.handoverFolder.path)
        XCTAssertEqual(names, ["result.json"])
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    /// The hand-over never makes folders in the launcher's data: a missing folder is an error.
    func testTheAtomicWriteNeedsTheFolder() {
        let url = fixture.root.appendingPathComponent("missing/result.json")
        XCTAssertThrowsError(try AtomicFile.write(Data("{}".utf8), to: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }
}
