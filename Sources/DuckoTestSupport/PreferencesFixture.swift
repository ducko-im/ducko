import Foundation

/// A preferences store of its own, removed again with the fixture.
public final class PreferencesFixture {
    private let suiteName = "im.ducko.tests.\(UUID().uuidString)"
    public let defaults: UserDefaults

    public init() {
        self.defaults = UserDefaults(suiteName: suiteName)!
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}
