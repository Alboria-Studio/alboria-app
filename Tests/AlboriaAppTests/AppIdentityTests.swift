import XCTest
@testable import AlboriaApp

/// The DEV install and the published app never share a folder, and DEV never updates.
final class AppIdentityTests: XCTestCase {
    private let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support")
    private let documents = URL(fileURLWithPath: "/Users/someone/Documents")

    private func identity(dev: Bool, updater: Bool = true) -> AppIdentity {
        AppIdentity(bundleIdentifier: dev ? "org.alboria.app.dev" : "org.alboria.app",
                    displayName: dev ? "Alboria App (DEV)" : "Alboria App",
                    isDev: dev, updaterEnabled: updater, applicationSupport: support, documents: documents)
    }

    func testFoldersAreSeparate() {
        let dev = identity(dev: true)
        let published = identity(dev: false)
        XCTAssertEqual(dev.dataFolder.path, "/Users/someone/Library/Application Support/org.alboria.app.dev")
        XCTAssertEqual(published.dataFolder.path, "/Users/someone/Library/Application Support/org.alboria.app")
        XCTAssertEqual(dev.defaultSavesFolder.path, "/Users/someone/Documents/Alboria (DEV)/Saves")
        XCTAssertEqual(published.defaultSavesFolder.path, "/Users/someone/Documents/Alboria/Saves")
    }

    func testDevNeverUpdates() {
        XCTAssertFalse(identity(dev: true, updater: true).updaterEnabled)
        XCTAssertTrue(identity(dev: false, updater: true).updaterEnabled)
    }

    func testWindowTitleCarriesTheDevMark() {
        XCTAssertEqual(identity(dev: true).windowTitle, "Alboria App (DEV)")
        XCTAssertEqual(identity(dev: false).windowTitle, "Alboria App")
    }

    func testFlagParsing() {
        XCTAssertTrue(AppIdentity.flag("YES", default: false))
        XCTAssertFalse(AppIdentity.flag("NO", default: true))
        XCTAssertTrue(AppIdentity.flag(nil, default: true))
    }

    /// The tests run inside the Debug build, which is the DEV install.
    func testRunningBuildIsTheDevInstall() {
        let current = AppIdentity.current
        XCTAssertEqual(current.bundleIdentifier, "org.alboria.app.dev")
        XCTAssertTrue(current.isDev)
        XCTAssertFalse(current.updaterEnabled)
        XCTAssertTrue(AppIdentity.compiledAsDev, "ALBORIA_DEV must be set in the DEV configuration")
    }
}
