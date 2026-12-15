import AppKit

/// The App's life-cycle events that SwiftUI does not give: launch arguments, every activation and
/// quitting. Azura's hand-over needs all three.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let handover = AzuraHandover.forApp(identity: .current, signIn: UnavailableHandoverSignIn())

    /// True while the App only hosts the unit tests: the hand-over then never touches the real
    /// launcher's folder (the tests drive their own instances).
    private let hostsTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !hostsTests else { return }
        handover.handleArguments(CommandLine.arguments)
        handover.lookForExport()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !hostsTests else { return }
        handover.lookForExport()
    }

    func applicationWillTerminate(_ notification: Notification) {
        handover.applicationWillTerminate()
    }
}
