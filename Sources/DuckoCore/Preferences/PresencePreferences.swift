import Foundation

/// What contacts see of the user's presence.
@MainActor @Observable
public final class PresencePreferences {
    private enum Keys {
        static let sharesIdle = "presenceSharesIdle"
    }

    public static let shared = PresencePreferences(defaults: PreferencesDefaults.store)

    private let defaults: UserDefaults

    /// Whether contacts see when the user is idle: automatic Away, and since when. A change takes effect through
    /// `PresenceService.setSharesIdle(_:)`.
    public var sharesIdle: Bool {
        didSet { defaults.set(sharesIdle, forKey: Keys.sharesIdle) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.sharesIdle = defaults.object(forKey: Keys.sharesIdle) as? Bool ?? true
    }
}
