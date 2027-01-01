import AppKit
import SwiftUI

struct GeneralPreferencesView: View {
    @Environment(GeneralPreferences.self) private var preferences
    @Environment(\.updateSettings) private var updateSettings
    @Environment(\.appearsActive) private var appearsActive
    @State private var linkHandler = LinkHandlerSetting()

    var body: some View {
        Form {
            Section("Application") {
                Toggle("Show Ducko in menu bar", isOn: Bindable(preferences).showInMenuBar)
                    .accessibilityIdentifier("showInMenuBarToggle")

                Toggle("Launch at login", isOn: Bindable(preferences).launchAtLogin)
                    .disabled(!preferences.isLaunchAtLoginAvailable)
                    .help(preferences.isLaunchAtLoginAvailable ? "" : "Only available in release builds")

                if linkHandler.offersChoice {
                    Picker("Default XMPP app", selection: Binding(
                        get: { linkHandler.currentID },
                        set: { id in Task { await linkHandler.choose(id) } }
                    )) {
                        ForEach(linkHandler.apps) { app in
                            Label {
                                Text(app.name)
                            } icon: {
                                Image(nsImage: Self.menuIcon(of: app))
                            }
                            .tag(Optional(app.id))
                        }
                    }
                    .labelStyle(.titleAndIcon)
                    .accessibilityIdentifier("default-xmpp-app-picker")
                }
            }

            UpdatesPreferencesSection(settings: updateSettings)
        }
        .formStyle(.grouped)
        .frame(height: linkHandler.offersChoice ? 360 : 320)
        .onChange(of: appearsActive) {
            guard appearsActive else { return }
            linkHandler.refresh()
        }
    }

    private static func menuIcon(of app: LinkHandlerSetting.App) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.url.path(percentEncoded: false))
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}
