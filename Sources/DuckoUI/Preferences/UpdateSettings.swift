import SwiftUI

/// The updater's two automatic-update choices, built by the app so Preferences can offer them
/// without DuckoUI importing Sparkle. The getters must read observable state, so the section refreshes when the
/// updater changes a value itself.
public struct UpdateSettings {
    let automaticallyChecks: @MainActor () -> Bool
    let setAutomaticallyChecks: @MainActor (Bool) -> Void
    let automaticallyDownloads: @MainActor () -> Bool
    let setAutomaticallyDownloads: @MainActor (Bool) -> Void

    public init(
        automaticallyChecks: @escaping @MainActor () -> Bool,
        setAutomaticallyChecks: @escaping @MainActor (Bool) -> Void,
        automaticallyDownloads: @escaping @MainActor () -> Bool,
        setAutomaticallyDownloads: @escaping @MainActor (Bool) -> Void
    ) {
        self.automaticallyChecks = automaticallyChecks
        self.setAutomaticallyChecks = setAutomaticallyChecks
        self.automaticallyDownloads = automaticallyDownloads
        self.setAutomaticallyDownloads = setAutomaticallyDownloads
    }
}

public extension EnvironmentValues {
    /// Nil when Ducko runs without an updater, as it does outside an app bundle.
    @Entry var updateSettings: UpdateSettings?
}
