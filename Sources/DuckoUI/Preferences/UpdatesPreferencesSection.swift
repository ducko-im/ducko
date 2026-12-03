import SwiftUI

/// Writes a value back only when the user flips its toggle. Writing even an unchanged value records it as the
/// user's choice, and a recorded checks choice skips the updater's own permission prompt.
struct UpdatesPreferencesSection: View {
    let settings: UpdateSettings?

    var body: some View {
        let automaticallyChecks = settings?.automaticallyChecks() ?? false
        let automaticallyDownloads = settings?.automaticallyDownloads() ?? false

        Section("Updates") {
            Toggle("Automatically check for updates", isOn: Binding {
                automaticallyChecks
            } set: { newValue in
                settings?.setAutomaticallyChecks(newValue)
            })
            .accessibilityIdentifier("automaticallyCheckForUpdatesToggle")

            Toggle("Automatically download and install updates", isOn: Binding {
                automaticallyDownloads
            } set: { newValue in
                settings?.setAutomaticallyDownloads(newValue)
            })
            .accessibilityIdentifier("automaticallyDownloadUpdatesToggle")
            .disabled(!automaticallyChecks)
        }
        .disabled(settings == nil)
        .help(settings == nil ? "Only available in the packaged app" : "")
    }
}
