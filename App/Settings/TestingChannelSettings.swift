import Foundation
import Observation

/// Whether the player wants testing builds of the Alboria apps and games, on top of the releases.
///
/// It is an opt-in, off by default, and it counts only for an account the server marks as a tester:
/// the testing channel answers anyone else with `not_tester`. Kept in the install's own defaults, so
/// the DEV install has its own.
@MainActor
@Observable
final class TestingChannelSettings {
    /// The defaults key. Absent means the player never chose (off).
    nonisolated static let key = "testing.builds"

    /// The player's choice; false until they opt in.
    var testingBuilds: Bool {
        didSet { defaults.set(testingBuilds, forKey: Self.key) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        testingBuilds = defaults.bool(forKey: Self.key)
    }

    /// Whether testing builds are offered: only to a tester who opted in.
    func offersTestingBuilds(tester: Bool) -> Bool { tester && testingBuilds }
}
