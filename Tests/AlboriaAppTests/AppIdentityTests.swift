import XCTest
@testable import AlboriaApp

/// The DEV install and the published app never share a folder, and DEV never updates.
final class AppIdentityTests: XCTestCase {
    private let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support")

    private func identity(dev: Bool, updater: Bool = true) -> AppIdentity {
        AppIdentity(bundleIdentifier: dev ? "org.alboria.app.dev" : "org.alboria.app",
                    displayName: dev ? "Alboria App (DEV)" : "Alboria App",
                    isDev: dev, updaterEnabled: updater, applicationSupport: support)
    }

    func testFoldersAreSeparate() {
        let dev = identity(dev: true)
        let published = identity(dev: false)
        XCTAssertEqual(dev.dataFolder.path, "/Users/someone/Library/Application Support/org.alboria.app.dev")
        XCTAssertEqual(published.dataFolder.path, "/Users/someone/Library/Application Support/org.alboria.app")
        XCTAssertEqual(dev.defaultSavesFolder.path,
                       "/Users/someone/Library/Application Support/org.alboria.app.dev/Saves")
        XCTAssertEqual(published.defaultSavesFolder.path,
                       "/Users/someone/Library/Application Support/org.alboria.app/Saves")
    }

    /// The saves folder sits inside the install's own data folder, never under Documents.
    func testSavesFolderIsInsideTheDataFolder() {
        for dev in [true, false] {
            let identity = identity(dev: dev)
            XCTAssertEqual(identity.defaultSavesFolder.deletingLastPathComponent().standardizedFileURL,
                           identity.dataFolder.standardizedFileURL)
            XCTAssertFalse(identity.defaultSavesFolder.path.contains("/Documents/"))
        }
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
