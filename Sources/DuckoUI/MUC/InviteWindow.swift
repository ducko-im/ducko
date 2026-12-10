import DuckoCore
import SwiftUI

/// A room's Invite window. A sent invitation closes it, and a refused or invalid one keeps it open with the error. An
/// invitation refused after the window closed leaves its error in the Contacts notice, opening Contacts so the notice
/// is seen.
public struct InviteWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    private let ref: RoomInviteRef
    @State private var jidString = ""
    @State private var reason = ""
    @State private var errorMessage: String?
    @State private var submission = SubmissionOpenings()
    @FocusState private var isAddressFocused: Bool

    public init(ref: RoomInviteRef) {
        self.ref = ref
    }

    /// The room's name, so invitations to two rooms open in windows told apart by their titles.
    private var roomName: String {
        let room = environment.chatService.openConversations.first {
            $0.accountID == ref.accountID && $0.jid.description == ref.roomJID
        }
        return room?.displayTitle ?? ref.roomJID
    }

    public var body: some View {
        TaskForm(
            explanation: "They’ll get an invitation to join this room.",
            primaryTitle: "Invite",
            primaryIdentifier: "invite-user-button",
            isPrimaryDisabled: jidString.isEmpty,
            isPrimaryInProgress: submission.isInProgress,
            errorMessage: errorMessage,
            errorIdentifier: "invite-user-error",
            primaryAction: invite
        ) {
            TextField("Address", text: $jidString, prompt: Text(verbatim: "alice@example.com"))
                .focused($isAddressFocused)
                .accessibilityIdentifier("invite-user-jid-field")

            TextField("Message", text: $reason, prompt: Text("Optional"))
                .accessibilityIdentifier("invite-user-reason-field")
        }
        .defaultFocus($isAddressFocused, true)
        .navigationTitle("Invite to \(roomName)")
        .containerAccessibilityIdentifier(AccountIndicator.qualified(
            "invite-window-\(ref.roomJID)", accountID: ref.accountID, qualify: true, accountService: environment.accountService
        ))
        .onDisappear { submission.close() }
    }

    private func invite() {
        let trimmed = jidString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !submission.isInProgress else { return }
        guard JIDValidation.isValidUserOrRoomJID(trimmed) else {
            errorMessage = "Invalid JID: \(trimmed)"
            return
        }
        errorMessage = nil
        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)

        let token = submission.begin()
        Task {
            defer { submission.finish(token) }
            do {
                try await environment.chatService.inviteUser(
                    jidString: trimmed,
                    toRoomJIDString: ref.roomJID,
                    reason: trimmedReason.isEmpty ? nil : trimmedReason,
                    accountID: ref.accountID
                )
                if submission.isCurrent(token) { dismiss() }
            } catch {
                if submission.isCurrent(token) {
                    errorMessage = error.localizedDescription
                } else {
                    contactList.presentFailureInContacts(
                        error, subject: ref.roomJID, accountID: ref.accountID, environment: environment, openWindow: openWindow
                    )
                }
            }
        }
    }
}
