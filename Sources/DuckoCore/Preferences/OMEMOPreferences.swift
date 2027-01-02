import Foundation

@MainActor @Observable
public final class OMEMOPreferences {
    private enum Keys {
        static let trustOnFirstUse = "omemoTrustOnFirstUse"
        static let encryptByDefault = "omemoEncryptByDefault"
    }

    public static let shared = OMEMOPreferences(defaults: PreferencesDefaults.store)

    private let defaults: UserDefaults

    public var trustOnFirstUse: Bool {
        didSet { defaults.set(trustOnFirstUse, forKey: Keys.trustOnFirstUse) }
    }

    public var encryptByDefault: Bool {
        didSet { defaults.set(encryptByDefault, forKey: Keys.encryptByDefault) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.trustOnFirstUse = defaults.object(forKey: Keys.trustOnFirstUse) as? Bool ?? false
        self.encryptByDefault = defaults.object(forKey: Keys.encryptByDefault) as? Bool ?? false
    }
}
