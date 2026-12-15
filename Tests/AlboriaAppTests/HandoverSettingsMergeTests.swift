import XCTest
@testable import AlboriaApp

/// The launcher's settings fill in what the player has not set in the App, and nothing else.
final class HandoverSettingsMergeTests: XCTestCase {
    private var store: TestDefaults!
    private let merge = HandoverSettingsMerge(availableLocalizations: ["en", "es", "pt-BR", "zh-Hant", "zh-Hans"])

    override func setUp() {
        store = TestDefaults()
    }

    override func tearDown() {
        store.remove()
    }

    private func settings(language: String? = "es", testingBuilds: Bool? = true, tester: Bool? = true,
                          overlayKey: String? = "F2") -> AzuraExport.Settings {
        AzuraExport.Settings(uiLanguage: language, account: "alboria", overlayKey: overlayKey,
                             testingBuilds: testingBuilds, tester: tester, minimizeWhilePlaying: true)
    }

    func testFillsAFreshApp() {
        let outcome = merge.apply(settings(), to: store.target)
        XCTAssertEqual(outcome.applied, ["ui_language", "testing_builds"])
        XCTAssertEqual(outcome.skipped, [])
        XCTAssertEqual(store.defaults.stringArray(forKey: HandoverSettingsMerge.languageKey), ["es"])
        XCTAssertTrue(store.defaults.bool(forKey: TestingChannelSettings.key))
    }

    func testNeverOverwritesThePlayersSettings() {
        store.defaults.set(["en"], forKey: HandoverSettingsMerge.languageKey)
        store.defaults.set(false, forKey: TestingChannelSettings.key)
        let outcome = merge.apply(settings(), to: store.target)
        XCTAssertEqual(outcome.applied, [])
        XCTAssertEqual(outcome.skipped, ["ui_language", "testing_builds"])
        XCTAssertEqual(store.defaults.stringArray(forKey: HandoverSettingsMerge.languageKey), ["en"])
        XCTAssertFalse(store.defaults.bool(forKey: TestingChannelSettings.key))
    }

    /// A second hand-over finds its own earlier values: equal, so neither applied nor skipped.
    func testAnEqualValueIsLeftWithoutBeingSkipped() {
        _ = merge.apply(settings(), to: store.target)
        let again = merge.apply(settings(), to: store.target)
        XCTAssertEqual(again.applied, [])
        XCTAssertEqual(again.skipped, [])
    }

    func testTheTestingPreferenceCountsOnlyForATester() {
        for tester in [false, nil] as [Bool?] {
            let outcome = merge.apply(settings(testingBuilds: true, tester: tester), to: store.target)
            XCTAssertFalse(outcome.applied.contains("testing_builds"))
            XCTAssertNil(store.defaults.object(forKey: TestingChannelSettings.key))
            XCTAssertTrue(outcome.ignored.contains { $0.hasPrefix("testing_builds") })
        }
    }

    /// The language counts as set only when the player set it in this App, not system-wide.
    func testTheSystemLanguageDoesNotCountAsThePlayers() {
        XCTAssertNotNil(store.defaults.object(forKey: HandoverSettingsMerge.languageKey), "the global domain has one")
        XCTAssertNil(store.target.ownValue(forKey: HandoverSettingsMerge.languageKey))
        XCTAssertEqual(merge.apply(settings(), to: store.target).applied.first, "ui_language")
    }

    func testAutoLeavesTheLanguageAlone() {
        let outcome = merge.apply(settings(language: "auto"), to: store.target)
        XCTAssertFalse(outcome.applied.contains("ui_language"))
        XCTAssertNil(store.target.ownValue(forKey: HandoverSettingsMerge.languageKey))
    }

    func testALanguageTheAppLacksIsNotApplied() {
        let outcome = merge.apply(settings(language: "hu"), to: store.target)
        XCTAssertFalse(outcome.applied.contains("ui_language"))
        XCTAssertNil(store.target.ownValue(forKey: HandoverSettingsMerge.languageKey))
        XCTAssertTrue(outcome.ignored.contains { $0.contains("hu") })
    }

    func testTheOverlayKeyIsNeverImported() {
        let outcome = merge.apply(settings(overlayKey: "F9"), to: store.target)
        XCTAssertFalse(outcome.applied.contains("overlay_key"))
        XCTAssertFalse(outcome.skipped.contains("overlay_key"))
        XCTAssertTrue(outcome.ignored.contains { $0.hasPrefix("overlay_key") })
    }

    func testNoSettingsChangeNothing() {
        XCTAssertEqual(merge.apply(nil, to: store.target), HandoverSettingsOutcome())
    }

    func testLanguageMapping() {
        let available = ["en", "es", "pt-BR", "zh-Hant", "zh-Hans", "fr"]
        XCTAssertEqual(HandoverSettingsMerge.localization(for: "es", among: available), "es")
        XCTAssertEqual(HandoverSettingsMerge.localization(for: "ES", among: available), "es")
        XCTAssertEqual(HandoverSettingsMerge.localization(for: "pt", among: available), "pt-BR")
        XCTAssertEqual(HandoverSettingsMerge.localization(for: "zh-Hant", among: available), "zh-Hant")
        XCTAssertEqual(HandoverSettingsMerge.localization(for: "zh_Hant", among: available), "zh-Hant")
        XCTAssertEqual(HandoverSettingsMerge.localization(for: "fr-CA", among: available), "fr")
        XCTAssertNil(HandoverSettingsMerge.localization(for: "zh-Hant", among: ["zh-Hans"]))
        XCTAssertNil(HandoverSettingsMerge.localization(for: "ja", among: available))
    }

    @MainActor
    func testTheTestingChannelSettingIsAnOptIn() {
        let fresh = TestingChannelSettings(defaults: store.defaults)
        XCTAssertFalse(fresh.testingBuilds)
        XCTAssertFalse(fresh.offersTestingBuilds(tester: true))
        fresh.testingBuilds = true
        let chosen = TestingChannelSettings(defaults: store.defaults)
        XCTAssertTrue(chosen.testingBuilds, "the choice is kept")
        XCTAssertTrue(chosen.offersTestingBuilds(tester: true))
        XCTAssertFalse(chosen.offersTestingBuilds(tester: false))
    }
}
