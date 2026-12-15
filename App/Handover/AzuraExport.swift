import CryptoKit
import Foundation

/// The export Azura's launcher hands the App in step 1 (alboria-notes `alboria-app/azura-handover.md`,
/// section 4): the launcher, its settings, the account and where the game's data is.
///
/// Only what the App uses in step 1 is modelled, and only `format`, `step` and the launcher's identity
/// are required. Fields the App does not know are ignored (contract section 8), and the whole file is
/// kept byte for byte (`AzuraExportReader.Accepted.data`), so nothing a later step needs is lost.
struct AzuraExport: Decodable, Equatable, Sendable {
    /// The only format this App reads.
    static let supportedFormat = 1
    /// The step the launcher writes; `sera` is what the App itself writes before step 2.
    static let appStep = "app"

    var format: Int
    var step: String
    var writtenAt: String?
    var launcher: Launcher
    var settings: Settings?
    /// Present only when the launcher was signed in to Alboria; absent in local mode.
    var account: Account?

    struct Launcher: Decodable, Equatable, Sendable {
        var version: String?
        var bundleId: String
        var appPath: String?
        var dataFolder: String
        var installationKey: String?
    }

    /// The launcher's settings the App may take over. `overlayKey` is read only to be logged: it is
    /// Azura's in-game key, which stays in `azura.toml` with the game.
    struct Settings: Decodable, Equatable, Sendable {
        var uiLanguage: String?
        var account: String?
        var overlayKey: String?
        var testingBuilds: Bool?
        var tester: Bool?
        var minimizeWhilePlaying: Bool?

        /// The settings keys this App understands, as the export spells them. Any other is logged.
        static let knownKeys: Set<String> = [
            "ui_language", "account", "overlay_key", "testing_builds", "tester", "minimize_while_playing",
        ]
    }

    struct Account: Decodable, Equatable, Sendable {
        var alboriaAccountId: Int?
        /// `Gamertag#97`, shown only, never compared.
        var displayName: String?
    }

    /// True when the launcher was in local mode: no Alboria account to sign in to.
    var isLocalMode: Bool { account?.alboriaAccountId == nil }

    /// The decoder for every hand-over file: the contract's keys are snake_case.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

/// Why an export is refused. Every refusal is answered with `export_invalid`; the message is for the
/// log and the launcher's diagnostic file.
struct AzuraExportError: Error, Equatable, Sendable, CustomStringConvertible {
    let message: String
    var description: String { message }
}

/// Reads and checks the launcher's export (contract section 5, point 1).
///
/// An export is accepted only when all of these hold:
/// - the file lies inside the paired launcher's data folder, which the App computes itself;
/// - it is a small JSON file whose `format` is 1 and whose `step` is `app`;
/// - `launcher.bundle_id` is the paired launcher's and `launcher.data_folder` is that same folder;
/// - the file lies inside the folder the export names.
/// The first check comes before the file is read, so nothing outside the launcher's folder is opened.
struct AzuraExportReader: Sendable {
    /// No real export comes near this; a bigger file is not one.
    static let maximumSize = 1 << 20

    /// An accepted export, with the exact bytes it was read from.
    struct Accepted: Equatable, Sendable {
        let export: AzuraExport
        let data: Data
        /// The settings keys the App does not know, for the log.
        let unknownSettingsKeys: [String]

        /// SHA-256 of the bytes, hex: what tells one export from another (`HandoverRecord`).
        var digest: String { Self.digest(of: data) }

        static func digest(of data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    let launcher: AzuraLauncherFolder

    func read(_ url: URL) throws(AzuraExportError) -> Accepted {
        guard url.isFileURL, url.path.hasPrefix("/") else {
            throw AzuraExportError(message: "The export path is not an absolute file path: \(url)")
        }
        guard url.isInside(launcher.dataFolder) else {
            throw AzuraExportError(message: "The export is outside the launcher's data folder: \(url.path)")
        }
        let data = try load(url)

        // The format first, on its own, so a later format is refused for what it is and not for a
        // field it moved.
        struct FormatOnly: Decodable { var format: Int }
        guard let format = try? AzuraExport.decoder().decode(FormatOnly.self, from: data).format else {
            throw AzuraExportError(message: "The export is not JSON with a numeric format")
        }
        guard format == AzuraExport.supportedFormat else {
            throw AzuraExportError(message: "The export's format \(format) is not supported (only \(AzuraExport.supportedFormat))")
        }

        let export: AzuraExport
        do {
            export = try AzuraExport.decoder().decode(AzuraExport.self, from: data)
        } catch {
            throw AzuraExportError(message: "The export could not be read: \(error)")
        }
        guard export.step == AzuraExport.appStep else {
            throw AzuraExportError(message: "The export's step is \"\(export.step)\", not \"\(AzuraExport.appStep)\"")
        }
        guard export.launcher.bundleId == launcher.bundleIdentifier else {
            throw AzuraExportError(message: "The export comes from \(export.launcher.bundleId), not \(launcher.bundleIdentifier)")
        }
        let named = URL(fileURLWithPath: export.launcher.dataFolder, isDirectory: true)
        guard export.launcher.dataFolder.hasPrefix("/"),
              named.resolvedFileURL.path == launcher.dataFolder.resolvedFileURL.path else {
            throw AzuraExportError(message: "The export names another data folder: \(export.launcher.dataFolder)")
        }
        guard url.isInside(named) else {
            throw AzuraExportError(message: "The export is outside the data folder it names")
        }
        return Accepted(export: export, data: data, unknownSettingsKeys: Self.unknownSettingsKeys(in: data))
    }

    /// The file's bytes, refusing anything that is not a regular file of a reasonable size.
    private func load(_ url: URL) throws(AzuraExportError) -> Data {
        let values: URLResourceValues
        do {
            values = try url.resolvedFileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        } catch {
            throw AzuraExportError(message: "The export cannot be found: \(url.path)")
        }
        guard values.isRegularFile == true else {
            throw AzuraExportError(message: "The export is not a regular file: \(url.path)")
        }
        guard let size = values.fileSize, size <= Self.maximumSize else {
            throw AzuraExportError(message: "The export is larger than \(Self.maximumSize) bytes")
        }
        do {
            return try Data(contentsOf: url.resolvedFileURL)
        } catch {
            throw AzuraExportError(message: "The export could not be read: \(error.localizedDescription)")
        }
    }

    /// The keys of `settings` this App does not know, sorted.
    private static func unknownSettingsKeys(in data: Data) -> [String] {
        struct SettingsOnly: Decodable { var settings: [String: JSONValue]? }
        let keys = (try? JSONDecoder().decode(SettingsOnly.self, from: data))?.settings?.keys
        return (keys.map(Array.init) ?? []).filter { !AzuraExport.Settings.knownKeys.contains($0) }.sorted()
    }
}
