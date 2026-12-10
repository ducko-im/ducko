import DuckoCore
import SwiftUI

struct NewChatSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    var onStartChat: (String, UUID) -> Void
    @State private var jidString = ""
    @State private var selectedAccountID: UUID?
    @State private var errorMessage: String?
    @FocusState private var isAddressFocused: Bool

    private var account: Account? {
        environment.accountService.enabledAccounts.first { $0.id == selectedAccountID }
    }

    var body: some View {
        TaskForm(
            explanation: nil,
            primaryTitle: "Start Chat",
            primaryIdentifier: "start-chat-button",
            isPrimaryDisabled: jidString.isEmpty || account == nil,
            errorMessage: errorMessage,
            errorIdentifier: "new-chat-error",
            primaryAction: startChat
        ) {
            TextField("Address", text: $jidString, prompt: Text(verbatim: "alice@example.com"))
                .focused($isAddressFocused)
                .accessibilityIdentifier("new-chat-jid-field")

            AccountPicker(selection: $selectedAccountID, accessibilityID: "new-chat-account-picker")
        }
        .defaultFocus($isAddressFocused, true)
        .enabledAccountSelection($selectedAccountID)
    }

    private func startChat() {
        let trimmed = jidString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let accountID = account?.id else { return }
        guard JIDValidation.isValidUserOrRoomJID(trimmed) else {
            errorMessage = "Invalid JID: \(trimmed)"
            return
        }
        errorMessage = nil
        onStartChat(trimmed, accountID)
        dismiss()
    }
}
