import Foundation

/// Which install this build is (the DEV install or the published app) and everything that follows
/// from it: names, folders and whether the updater may run.
///
/// The identity is decided at build time by the configuration's xcconfig (Config/Dev.xcconfig or
/// Config/Published.xcconfig), which writes it into Info.plist. Nothing at run time can turn one
/// install into the other, so the two never share an identifier, a data folder or a saves folder.
struct AppIdentity: Equatable, Sendable {
    /// `org.alboria.app` or `org.alboria.app.dev`.
    let bundleIdentifier: String
    /// "Alboria App" or "Alboria App (DEV)".
    let displayName: String
    /// True for the DEV install.
    let isDev: Bool
    /// False on the DEV install, always. The updater itself (Sparkle) comes later.
    let updaterEnabled: Bool
    /// `~/Library/Application Support/<bundle identifier>`: settings, caches, downloaded games.
    let dataFolder: URL
    /// Where game saves go unless the player picks another folder.
    let defaultSavesFolder: URL

    /// The window title: the display name, which already carries "(DEV)" on the DEV install.
    var windowTitle: String { displayName }

    init(bundleIdentifier: String, displayName: String, isDev: Bool, updaterEnabled: Bool,
         applicationSupport: URL, documents: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.isDev = isDev
        // The DEV install never updates itself, whatever its Info.plist says.
        self.updaterEnabled = updaterEnabled && !isDev
        self.dataFolder = applicationSupport.appendingPathComponent(bundleIdentifier, isDirectory: true)
        self.defaultSavesFolder = documents
            .appendingPathComponent(isDev ? "Alboria (DEV)" : "Alboria", isDirectory: true)
            .appendingPathComponent("Saves", isDirectory: true)
    }

    /// The identity of the running app, read from its Info.plist.
    static let current: AppIdentity = {
        let bundle = Bundle.main
        let info = bundle.infoDictionary ?? [:]
        let fileManager = FileManager.default
        return AppIdentity(
            bundleIdentifier: bundle.bundleIdentifier ?? "org.alboria.app.dev",
            displayName: info["CFBundleDisplayName"] as? String ?? "Alboria App (DEV)",
            // A missing key reads as DEV, so a broken build can never pass for the published app.
            isDev: flag(info["AlboriaDevBuild"], default: true),
            updaterEnabled: flag(info["AlboriaUpdaterEnabled"], default: false),
            applicationSupport: fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
            documents: fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        )
    }()

    /// Whether this binary was compiled with ALBORIA_DEV (development-only code included). It always
    /// agrees with the Info.plist flag, since both come from the same xcconfig.
    static let compiledAsDev: Bool = {
        #if ALBORIA_DEV
        return true
        #else
        return false
        #endif
    }()

    /// Reads a YES/NO build setting written into Info.plist.
    static func flag(_ value: Any?, default fallback: Bool) -> Bool {
        switch (value as? String)?.uppercased() {
        case "YES", "TRUE", "1": return true
        case "NO", "FALSE", "0": return false
        default: return fallback
        }
    }

    /// Creates the data folder if it is missing. The saves folder is created only when a game
    /// needs it, so the app does not touch ~/Documents (and trigger its privacy prompt) at launch.
    func prepareDataFolder() throws {
        try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
    }
}
