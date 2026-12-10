import XCTest
@testable import AlboriaApp

/// The Keychain store, on an item of its own (never the App's device credential).
final class KeychainStoreTests: XCTestCase {
    private var store: KeychainStore!

    override func setUpWithError() throws {
        store = KeychainStore(service: "org.alboria.app.dev.tests: keychain test", account: UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? store.delete()
    }

    func testMissingItemReadsAsNil() throws {
        XCTAssertNil(try store.read())
    }

    func testWritesReadsReplacesAndDeletes() throws {
        try store.write(Data("first".utf8))
        XCTAssertEqual(try store.read(), Data("first".utf8))
        try store.write(Data("second".utf8))
        XCTAssertEqual(try store.read(), Data("second".utf8))
        try store.delete()
        XCTAssertNil(try store.read())
    }

    func testDeletingAMissingItemSucceeds() throws {
        XCTAssertNoThrow(try store.delete())
    }

    func testItemsWithOtherAccountsAreSeparate() throws {
        let other = KeychainStore(service: store.service, account: store.account + "-other")
        defer { try? other.delete() }
        try store.write(Data("mine".utf8))
        XCTAssertNil(try other.read())
    }

    func testDEVAndPublishedInstallsNeverShareTheDeviceCredential() {
        let support = URL(fileURLWithPath: "/tmp")
        let dev = AppIdentity(bundleIdentifier: "org.alboria.app.dev", displayName: "Alboria App (DEV)", isDev: true,
                              updaterEnabled: false, applicationSupport: support)
        let published = AppIdentity(bundleIdentifier: "org.alboria.app", displayName: "Alboria App", isDev: false,
                                    updaterEnabled: true, applicationSupport: support)
        let api = APIConfig(baseURL: APIConfig.publishedBaseURL)
        let devStore = KeychainStore.deviceCredential(identity: dev, api: api)
        let publishedStore = KeychainStore.deviceCredential(identity: published, api: api)
        XCTAssertNotEqual(devStore.account, publishedStore.account)
        XCTAssertTrue(devStore.account.hasPrefix("org.alboria.app.dev "))
        XCTAssertTrue(publishedStore.account.hasPrefix("org.alboria.app "))
        // Each server has its own accounts, so each gets its own item.
        let local = KeychainStore.deviceCredential(identity: dev, api: APIConfig(baseURL: APIConfig.localBaseURL))
        XCTAssertNotEqual(devStore.account, local.account)
    }
}
