import Foundation
@testable import AlboriaApp

/// A throwaway Application Support with a launcher's data folder in it, for the hand-over tests.
struct HandoverFixture {
    let root: URL
    let support: URL
    let launcher: AzuraLauncherFolder
    let appData: URL

    init(bundleIdentifier: String = "com.gears3azura.launcher.dev") throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("handover-tests-\(UUID().uuidString)", isDirectory: true)
        support = root.appendingPathComponent("Application Support", isDirectory: true)
        launcher = AzuraLauncherFolder(bundleIdentifier: bundleIdentifier, applicationSupport: support)
        appData = support.appendingPathComponent("org.alboria.app.dev", isDirectory: true)
        try FileManager.default.createDirectory(at: launcher.handoverFolder, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// A format 1 export as the launcher writes it, with `changes` merged over the top level.
    func exportJSON(_ changes: [String: Any] = [:], settings: [String: Any]? = nil,
                    account: [String: Any]?? = .some(["alboria_account_id": 1234, "display_name": "Carolina#97"])) -> [String: Any] {
        var json: [String: Any] = [
            "format": 1,
            "step": "app",
            "written_at": "2026-12-13T10:00:00Z",
            "launcher": [
                "version": "1.0.0",
                "bundle_id": launcher.bundleIdentifier,
                "app_path": "/Applications/Azura Launcher (DEV).app",
                "data_folder": launcher.dataFolder.path,
                "installation_key": "AAAA",
            ],
            "settings": settings ?? [
                "ui_language": "auto",
                "account": "alboria",
                "overlay_key": "F1",
                "testing_builds": false,
                "tester": false,
                "minimize_while_playing": true,
            ],
            "game": [
                "game_folder": "/Users/someone/Gears of War 3",
                "game_folder_kind": "folder",
                "xex_sha256": "abc",
                "saves_folder": launcher.dataFolder.appendingPathComponent("Saves").path,
                "dlc": [],
            ],
        ]
        if let account {
            if let account { json["account"] = account }
        }
        for (key, value) in changes { json[key] = value }
        return json
    }

    /// Writes `json` as the export, by default at `handover/handover.json`, and returns its URL.
    @discardableResult
    func writeExport(_ json: [String: Any], to url: URL? = nil) throws -> URL {
        let url = url ?? launcher.exportFile
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: url)
        return url
    }

    /// The launcher's `result.json`, decoded, or nil when the App wrote none.
    func result() -> HandoverResult? {
        guard let data = try? Data(contentsOf: launcher.resultFile) else { return nil }
        return try? JSONDecoder().decode(HandoverResult.self, from: data)
    }
}

/// A preferences domain of its own, emptied when the test ends.
final class TestDefaults {
    let name = "handover-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    var target: DefaultsSettingsTarget { DefaultsSettingsTarget(defaults: defaults, domainName: name) }

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    func remove() {
        defaults.removePersistentDomain(forName: name)
    }
}
