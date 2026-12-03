import DuckoUI
import Sparkle

@Observable
@MainActor
final class UpdateManager {
    /// Sparkle crashes when running via `swift run` (no app bundle).
    /// Guard with bundle check — same pattern as NotificationManager.
    private let controller: SPUStandardUpdaterController? = {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }()

    private(set) var canCheckForUpdates = false
    private var automaticallyChecks = false
    private var automaticallyDownloads = false
    // periphery:ignore - Held to keep the KVO observations alive
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init() {
        guard let updater = controller?.updater else { return }
        // Sparkle changes these itself too: during an update session, from its permission prompt, and by reporting
        // automatic downloads as off while automatic checks are off.
        // KVO can report a change off the main thread, so each change re-reads the values on the main actor.
        // The first read comes after the observers are in place, so no change slips in between.
        self.observations = [\SPUUpdater.canCheckForUpdates, \.automaticallyChecksForUpdates, \.automaticallyDownloadsUpdates]
            .map { keyPath in
                updater.observe(keyPath) { [weak self] _, _ in
                    Task { @MainActor in self?.readUpdater() }
                }
            }
        readUpdater()
    }

    var settings: UpdateSettings? {
        guard let updater = controller?.updater else { return nil }
        return UpdateSettings(
            automaticallyChecks: { self.automaticallyChecks },
            setAutomaticallyChecks: { updater.automaticallyChecksForUpdates = $0 },
            automaticallyDownloads: { self.automaticallyDownloads },
            setAutomaticallyDownloads: { updater.automaticallyDownloadsUpdates = $0 }
        )
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    private func readUpdater() {
        let updater = controller?.updater
        canCheckForUpdates = updater?.canCheckForUpdates ?? false
        automaticallyChecks = updater?.automaticallyChecksForUpdates ?? false
        automaticallyDownloads = updater?.automaticallyDownloadsUpdates ?? false
    }
}
