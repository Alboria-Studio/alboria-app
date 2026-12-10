import OSLog
import SwiftUI

/// The Alboria App: a native macOS shell for the library, the social spaces and Sera Collection.
@main
struct AlboriaApp: App {
    private let identity = AppIdentity.current
    /// Launch arguments, activations and quitting, for Azura's hand-over.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// The player's account, shared by every view through the environment.
    @State private var session: SessionStore

    init() {
        let identity = self.identity
        let log = Logger(subsystem: identity.bundleIdentifier, category: "app")
        do {
            try identity.prepareDataFolder()
        } catch {
            log.error("Could not create the data or saves folder: \(error)")
        }
        log.info("Started \(identity.displayName, privacy: .public) (\(identity.bundleIdentifier, privacy: .public)), API \(APIConfig.current.baseString, privacy: .public)")
        let session = SessionStore.forApp(identity: identity)
        _session = State(initialValue: session)
        // The unit tests run inside the app: there it must not sign the player's own device in, nor
        // touch their Keychain item. Tests build stores of their own.
        if !Self.runningUnitTests {
            session.start()
        }
    }

    /// Whether this process hosts the unit tests (XCTest sets this variable in the test host).
    private static var runningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some Scene {
        WindowGroup(identity.windowTitle) {
            ContentView(identity: identity, handover: appDelegate.handover)
                .environment(session)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            // One window: the app is a single place, not a document editor.
            CommandGroup(replacing: .newItem) {}
        }
    }
}
