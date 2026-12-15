import Foundation

/// Where the hand-over writes the settings it takes over: the install's own preferences.
protocol HandoverSettingsTarget {
    /// The value set in this install for `key`, or nil when there is none. Values that only come from
    /// the system (the global `AppleLanguages`, for one) do not count: they are not the player's
    /// choice in this App.
    func ownValue(forKey key: String) -> Any?
    func set(_ value: Any, forKey key: String)
}

/// The install's preferences domain (`UserDefaults.standard` for the App, a suite in tests).
struct DefaultsSettingsTarget: HandoverSettingsTarget {
    let defaults: UserDefaults
    /// The domain's name: the bundle identifier for `.standard`, the suite's name otherwise.
    let domainName: String

    func ownValue(forKey key: String) -> Any? {
        defaults.persistentDomain(forName: domainName)?[key]
    }

    func set(_ value: Any, forKey key: String) {
        defaults.set(value, forKey: key)
    }
}

/// What the settings merge did, by the export's key names.
struct HandoverSettingsOutcome: Equatable, Sendable {
    /// Taken over into the App.
    var applied: [String] = []
    /// Kept as the player had set them in the App: the result's `skipped_settings`.
    var skipped: [String] = []
    /// Not taken, with why, for the log only (Azura's own keys, "auto", a language the App lacks…).
    var ignored: [String] = []
}

/// Takes the launcher's settings into the App (contract section 5, point 2):
///
/// - `ui_language` becomes the App's language (`AppleLanguages` in its own domain), mapped to one of
///   the App's localisations; "auto" and a language the App does not have leave it as it is.
/// - `testing_builds` becomes the App's testing-builds opt-in, only when the launcher's account is a
///   `tester`.
/// - `overlay_key` is not imported: it is Azura's in-game key and stays in `azura.toml`, which the
///   game is played from.
///
/// A value the player already set in the App is never overwritten; it is listed in `skipped` when it
/// differs from the launcher's (an equal one, as after an earlier hand-over, is simply left).
struct HandoverSettingsMerge {
    /// The macOS per-app language key.
    static let languageKey = "AppleLanguages"

    /// The App's localisations ("Base" excluded).
    var availableLocalizations: [String] = Bundle.main.localizations.filter { $0 != "Base" }

    func apply(_ settings: AzuraExport.Settings?, to target: HandoverSettingsTarget) -> HandoverSettingsOutcome {
        var outcome = HandoverSettingsOutcome()
        guard let settings else { return outcome }

        // The language.
        switch settings.uiLanguage {
        case nil:
            break
        case "auto"?:
            outcome.ignored.append("ui_language: auto, the App follows the system")
        case let code?:
            if let localization = Self.localization(for: code, among: availableLocalizations) {
                merge(key: "ui_language", appKey: Self.languageKey, value: [localization], into: target, outcome: &outcome)
            } else {
                outcome.ignored.append("ui_language: the App has no \(code) localisation")
            }
        }

        // The testing-builds opt-in, which counts only for a tester.
        if let testingBuilds = settings.testingBuilds {
            if settings.tester == true {
                merge(key: "testing_builds", appKey: TestingChannelSettings.key, value: testingBuilds, into: target, outcome: &outcome)
            } else {
                outcome.ignored.append("testing_builds: the launcher's account is not a tester")
            }
        }

        if settings.overlayKey != nil {
            outcome.ignored.append("overlay_key: Azura's in-game key, it stays in azura.toml")
        }
        if settings.minimizeWhilePlaying != nil {
            outcome.ignored.append("minimize_while_playing: the App has no such setting")
        }
        return outcome
    }

    private func merge<Value: Equatable>(key: String, appKey: String, value: Value, into target: HandoverSettingsTarget,
                                         outcome: inout HandoverSettingsOutcome) {
        if let existing = target.ownValue(forKey: appKey) {
            if (existing as? Value) != value { outcome.skipped.append(key) }
            return
        }
        target.set(value, forKey: appKey)
        outcome.applied.append(key)
    }

    /// The App localisation for a launcher language code (`es`, `pt`, `zh-Hant`…): the same code,
    /// else one with the same language (and the same script when the code names one). Nil when the
    /// App has none.
    static func localization(for code: String, among available: [String]) -> String? {
        let wanted = code.replacingOccurrences(of: "_", with: "-")
        if let exact = available.first(where: { $0.replacingOccurrences(of: "_", with: "-").caseInsensitiveCompare(wanted) == .orderedSame }) {
            return exact
        }
        let language = Locale.Language(identifier: wanted)
        guard let languageCode = language.languageCode else { return nil }
        let sameLanguage = available.filter { Locale.Language(identifier: $0).languageCode == languageCode }
        if let script = language.script {
            return sameLanguage.first { Locale.Language(identifier: $0).script == script }
        }
        // No script asked for: the plain language first ("pt" before "pt-BR"), else any variant.
        return sameLanguage.first { !$0.contains("-") && !$0.contains("_") } ?? sameLanguage.first
    }
}
