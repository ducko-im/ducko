import SwiftUI

struct GeneralPreferencesView: View {
    @Environment(GeneralPreferences.self) private var preferences
    @Environment(\.updateSettings) private var updateSettings

    var body: some View {
        Form {
            Section("Application") {
                Toggle("Show Ducko in menu bar", isOn: Bindable(preferences).showInMenuBar)
                    .accessibilityIdentifier("showInMenuBarToggle")

                Toggle("Launch at login", isOn: Bindable(preferences).launchAtLogin)
                    .disabled(!preferences.isLaunchAtLoginAvailable)
                    .help(preferences.isLaunchAtLoginAvailable ? "" : "Only available in release builds")
            }

            UpdatesPreferencesSection(settings: updateSettings)
        }
        .formStyle(.grouped)
        .frame(height: 320)
    }
}
