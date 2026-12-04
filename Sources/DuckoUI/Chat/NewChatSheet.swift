import DuckoCore
import SwiftUI

struct NewChatSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    var onStartChat: (String, UUID) -> Void
    @State private var jidString = ""
    @State private var selectedAccountID: UUID?
    @State private var errorMessage: String?

    private var account: Account? {
        environment.accountService.enabledAccounts.first { $0.id == selectedAccountID }
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("New Chat")
                .font(.headline)

            TextField("JID (e.g. bob@example.com)", text: $jidString)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)
                .accessibilityIdentifier("new-chat-jid-field")

            AccountPicker(selection: $selectedAccountID, accessibilityID: "new-chat-account-picker")
                .frame(maxWidth: 300)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
                    .accessibilityIdentifier("new-chat-error")
            }

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Start Chat") {
                    startChat()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(jidString.isEmpty || account == nil)
                .accessibilityIdentifier("start-chat-button")
            }
        }
        .padding(20)
        .frame(minWidth: 350)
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
