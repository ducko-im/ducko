import DuckoCore
import SwiftUI

/// The Custom Status window: a presence, a message, and whether to keep the message among the saved statuses. It starts
/// from what the Custom… item that opened it asked for, else from the global presence and message.
public struct CustomStatusWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(StatusBarPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @State private var presence = PresenceService.PresenceStatus.available
    @State private var message = ""
    @State private var saveStatus = false
    @State private var hasStarted = false
    @FocusState private var isMessageFocused: Bool

    public init() {}

    public var body: some View {
        TaskForm(
            explanation: nil,
            primaryTitle: "Set",
            primaryIdentifier: "custom-status-set-button",
            isPrimaryDisabled: false,
            primaryAction: setStatus
        ) {
            Picker("Status", selection: $presence) {
                ForEach(PresenceService.PresenceStatus.selectableCases, id: \.self) { status in
                    Text(status.displayName).tag(status)
                }
            }
            .accessibilityIdentifier("custom-status-picker")

            TextField("Message", text: $message, prompt: Text("Optional"))
                .focused($isMessageFocused)
                .accessibilityIdentifier("custom-status-message-field")

            Toggle("Save this status", isOn: $saveStatus)
        }
        .defaultFocus($isMessageFocused, true)
        // The Status pop-up comes first, so with keyboard navigation on, AppKit would hand it the keyboard.
        .takesKeyboardOnOpen { isMessageFocused = true }
        .containerAccessibilityIdentifier("custom-status-window")
        // A closed window keeps its state, so `onAppear` starts each opening. A request made while it is open restarts it.
        .onChange(of: preferences.requestedCustomStatus) { startFromRequest() }
        .onAppear { startFromRequest() }
        .onDisappear {
            hasStarted = false
            saveStatus = false
        }
    }

    private func startFromRequest() {
        let request = preferences.takeCustomStatusRequest()
        guard let preset = Self.startingPreset(request: request, hasStarted: hasStarted, presenceService: environment.presenceService) else {
            return
        }
        presence = preset.presence
        message = preset.message
        hasStarted = true
    }

    /// What the window starts from: a pending request, else, when it has not started, the global presence and message.
    /// Nil keeps what a started window shows.
    static func startingPreset(request: CustomStatusPreset?, hasStarted: Bool, presenceService: PresenceService) -> CustomStatusPreset? {
        if let request { return request }
        guard !hasStarted else { return nil }
        return CustomStatusPreset(presence: presenceService.myPresence, message: presenceService.myStatusMessage ?? "")
    }

    private func setStatus() {
        environment.applyCustomStatus(presence, message: message, saving: saveStatus, preferences: preferences)
        dismiss()
    }
}
