import XCTest
@testable import AlboriaApp

/// The launcher's export is read only from the paired launcher's own folder, only in format 1, and
/// only when it names that folder and that launcher.
final class AzuraExportReaderTests: XCTestCase {
    private var fixture: HandoverFixture!
    private var reader: AzuraExportReader { AzuraExportReader(launcher: fixture.launcher) }

    override func setUpWithError() throws {
        fixture = try HandoverFixture()
    }

    override func tearDown() {
        fixture.remove()
    }

    private func assertRefused(_ url: URL, containing text: String, file: StaticString = #filePath, line: UInt = #line) {
        do {
            _ = try reader.read(url)
            XCTFail("The export was accepted", file: file, line: line)
        } catch {
            XCTAssertTrue(error.message.contains(text), "\(error.message) does not mention \(text)", file: file, line: line)
        }
    }

    func testReadsAValidExport() throws {
        let url = try fixture.writeExport(fixture.exportJSON())
        let accepted = try reader.read(url)
        XCTAssertEqual(accepted.export.format, 1)
        XCTAssertEqual(accepted.export.step, "app")
        XCTAssertEqual(accepted.export.launcher.bundleId, "com.gears3azura.launcher.dev")
        XCTAssertEqual(accepted.export.account?.alboriaAccountId, 1234)
        XCTAssertEqual(accepted.export.account?.displayName, "Carolina#97")
        XCTAssertEqual(accepted.export.settings?.overlayKey, "F1")
        XCTAssertFalse(accepted.export.isLocalMode)
        XCTAssertEqual(accepted.data, try Data(contentsOf: url), "the bytes are kept as they were")
        XCTAssertEqual(accepted.digest.count, 64)
    }

    func testLocalModeHasNoAccount() throws {
        let url = try fixture.writeExport(fixture.exportJSON(account: .none))
        let accepted = try reader.read(url)
        XCTAssertNil(accepted.export.account)
        XCTAssertTrue(accepted.export.isLocalMode)
    }

    /// Contract section 8: readers ignore what they do not know; unknown settings are listed for the log.
    func testIgnoresUnknownFields() throws {
        var settings: [String: Any] = ["ui_language": "es", "gpu": "chosen", "future_flag": true]
        settings["tester"] = false
        var json = fixture.exportJSON(["added_later": ["x": 1]], settings: settings)
        var launcher = json["launcher"] as! [String: Any]
        launcher["channel"] = "release"
        json["launcher"] = launcher
        let accepted = try reader.read(try fixture.writeExport(json))
        XCTAssertEqual(accepted.export.settings?.uiLanguage, "es")
        XCTAssertEqual(accepted.unknownSettingsKeys, ["future_flag", "gpu"])
    }

    func testRefusesAnotherFormat() throws {
        assertRefused(try fixture.writeExport(fixture.exportJSON(["format": 2])), containing: "format 2")
    }

    /// A later format may change any other field: it is refused for its format, not for the rest.
    func testRefusesAnotherFormatWhateverItsShape() throws {
        assertRefused(try fixture.writeExport(["format": 2, "everything": "moved"]), containing: "format 2")
    }

    func testRefusesAFileThatIsNotAnExport() throws {
        try Data("not json".utf8).write(to: fixture.launcher.exportFile)
        assertRefused(fixture.launcher.exportFile, containing: "not JSON")
        assertRefused(try fixture.writeExport(["format": "1"]), containing: "not JSON")
    }

    func testRefusesTheSeraStep() throws {
        assertRefused(try fixture.writeExport(fixture.exportJSON(["step": "sera"])), containing: "step")
    }

    func testRefusesAMissingRequiredField() throws {
        var json = fixture.exportJSON()
        json["launcher"] = ["bundle_id": fixture.launcher.bundleIdentifier]
        assertRefused(try fixture.writeExport(json), containing: "could not be read")
    }

    func testRefusesAMissingFile() {
        assertRefused(fixture.launcher.exportFile, containing: "cannot be found")
    }

    func testRefusesAnOversizedFile() throws {
        var json = fixture.exportJSON()
        json["padding"] = String(repeating: "x", count: AzuraExportReader.maximumSize)
        assertRefused(try fixture.writeExport(json), containing: "larger")
    }

    func testRefusesAPathOutsideTheLauncherFolder() throws {
        let outside = fixture.support.appendingPathComponent("elsewhere/handover.json")
        assertRefused(try fixture.writeExport(fixture.exportJSON(), to: outside), containing: "outside")
    }

    /// A folder whose name only starts like the launcher's is not inside it.
    func testRefusesASiblingFolderWithALongerName() throws {
        let sibling = fixture.support.appendingPathComponent("com.gears3azura.launcher.devX/handover/handover.json")
        assertRefused(try fixture.writeExport(fixture.exportJSON(), to: sibling), containing: "outside")
    }

    func testRefusesDotDotEscapes() throws {
        let outside = fixture.support.appendingPathComponent("elsewhere.json")
        try fixture.writeExport(fixture.exportJSON(), to: outside)
        let sneaky = URL(fileURLWithPath: fixture.launcher.handoverFolder.path + "/../../elsewhere.json")
        assertRefused(sneaky, containing: "outside")
    }

    func testRefusesALinkThatLeadsOutside() throws {
        let outside = fixture.support.appendingPathComponent("elsewhere.json")
        try fixture.writeExport(fixture.exportJSON(), to: outside)
        let link = fixture.launcher.handoverFolder.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        assertRefused(link, containing: "outside")
    }

    /// The export may not name another folder, even one that contains it, to widen the check.
    func testRefusesAnExportThatNamesAnotherDataFolder() throws {
        var json = fixture.exportJSON()
        var launcher = json["launcher"] as! [String: Any]
        launcher["data_folder"] = fixture.support.path
        json["launcher"] = launcher
        assertRefused(try fixture.writeExport(json), containing: "another data folder")

        launcher["data_folder"] = "relative/path"
        json["launcher"] = launcher
        assertRefused(try fixture.writeExport(json), containing: "another data folder")
    }

    /// The DEV App reads only the DEV launcher's exports, and the published App only the published one's.
    func testRefusesTheOtherLaunchersBundleIdentifier() throws {
        var json = fixture.exportJSON()
        var launcher = json["launcher"] as! [String: Any]
        launcher["bundle_id"] = "com.gears3azura.launcher"
        json["launcher"] = launcher
        assertRefused(try fixture.writeExport(json), containing: "com.gears3azura.launcher,")

        let published = try HandoverFixture(bundleIdentifier: "com.gears3azura.launcher")
        defer { published.remove() }
        var devExport = published.exportJSON()
        var devLauncher = devExport["launcher"] as! [String: Any]
        devLauncher["bundle_id"] = "com.gears3azura.launcher.dev"
        devExport["launcher"] = devLauncher
        XCTAssertThrowsError(try AzuraExportReader(launcher: published.launcher).read(try published.writeExport(devExport)))
    }

    /// The tests run in the DEV build, which pairs with the DEV launcher only.
    func testTheDevBuildPairsWithTheDevLauncher() {
        XCTAssertEqual(AzuraLauncherFolder.pairedBundleIdentifier, "com.gears3azura.launcher.dev")
        XCTAssertTrue(AzuraLauncherFolder.current.dataFolder.path.hasSuffix("/Application Support/com.gears3azura.launcher.dev"))
    }
}
