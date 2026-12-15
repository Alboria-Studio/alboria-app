import OSLog
import SwiftUI

/// The Alboria App: a native macOS shell for the library, the social spaces and Sera Collection.
@main
struct AlboriaApp: App {
    private let identity = AppIdentity.current
    /// Launch arguments, activations and quitting, for Azura's hand-over.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let identity = self.identity
        let log = Logger(subsystem: identity.bundleIdentifier, category: "app")
        do {
            try identity.prepareDataFolder()
        } catch {
            log.error("Could not create the data or saves folder: \(error)")
        }
        log.info("Started \(identity.displayName, privacy: .public) (\(identity.bundleIdentifier, privacy: .public))")
    }

    var body: some Scene {
        WindowGroup(identity.windowTitle) {
            ContentView(identity: identity, handover: appDelegate.handover)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            // One window: the app is a single place, not a document editor.
            CommandGroup(replacing: .newItem) {}
        }
    }
}
