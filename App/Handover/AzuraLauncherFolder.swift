import Foundation

/// The Azura launcher whose hand-over this install accepts, and where its data folder is.
///
/// Each App install pairs with one launcher only: the published App with the published launcher
/// (`com.gears3azura.launcher`), the DEV App with the DEV launcher (`com.gears3azura.launcher.dev`).
/// The App computes this folder itself and never takes it from an export, so a file that names
/// another folder cannot make the App read or write outside the paired launcher's data.
struct AzuraLauncherFolder: Equatable, Sendable {
    /// The paired launcher's bundle identifier.
    let bundleIdentifier: String
    /// `~/Library/Application Support/<bundle identifier>`, the launcher's data folder.
    let dataFolder: URL

    init(bundleIdentifier: String, applicationSupport: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.dataFolder = applicationSupport.appendingPathComponent(bundleIdentifier, isDirectory: true)
    }

    /// `<data folder>/handover`, where the launcher writes its export and the App its answer.
    var handoverFolder: URL { dataFolder.appendingPathComponent("handover", isDirectory: true) }
    /// The export the launcher writes (contract section 4).
    var exportFile: URL { handoverFolder.appendingPathComponent("handover.json") }
    /// The App's answer (contract section 5, point 4).
    var resultFile: URL { handoverFolder.appendingPathComponent("result.json") }

    /// The launcher this build pairs with. Only DEV builds contain the DEV launcher's identifier, so
    /// the published App can never read a DEV launcher's export.
    static let pairedBundleIdentifier: String = {
        #if ALBORIA_DEV
        return "com.gears3azura.launcher.dev"
        #else
        return "com.gears3azura.launcher"
        #endif
    }()

    /// The paired launcher of the running build, in this user's Application Support.
    static let current = AzuraLauncherFolder(
        bundleIdentifier: pairedBundleIdentifier,
        applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    )
}

extension URL {
    /// This file URL with `.` and `..` removed and every symbolic link resolved, so two paths can be
    /// compared by what they point at.
    var resolvedFileURL: URL { standardizedFileURL.resolvingSymlinksInPath() }

    /// Whether this path lies strictly inside `folder`, compared component by component on the
    /// resolved paths (so `…/launcher.devX` is not inside `…/launcher.dev`, and a link that leads
    /// outside is caught).
    func isInside(_ folder: URL) -> Bool {
        let path = resolvedFileURL.pathComponents
        let base = folder.resolvedFileURL.pathComponents
        return path.count > base.count && Array(path.prefix(base.count)) == base
    }
}
