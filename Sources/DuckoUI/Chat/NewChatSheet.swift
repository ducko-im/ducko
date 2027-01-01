import DuckoCore
import SwiftUI

/// The New Chat sheet, which opens its chat in `container`. A newer request replaces the form of a sheet that is up, which
/// SwiftUI would otherwise only update, leaving the older address in place.
struct NewChatSheet: View {
    let request: NewChatRequest
    let container: ChatContainerState

    var body: some View {
        NewChatForm(request: request, container: container)
            .id(request.id)
    }
}

private struct NewChatForm: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    private let request: NewChatRequest
    private let container: ChatContainerState
    @State private var jidString: String
    @State private var selectedAccountID: UUID?
    @State private var errorMessage: String?
    @FocusState private var isAddressFocused: Bool

    init(request: NewChatRequest, container: ChatContainerState) {
        self.request = request
        self.container = container
        _jidString = State(initialValue: request.address)
    }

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
        container.open(trimmed, accountID: accountID, draft: request.draft)
        dismiss()
    }
}
