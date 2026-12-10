import DuckoCore
import SwiftUI

/// The Add Contact window. A failed add keeps it open with the error. An add that only partly completes closes it and
/// leaves the reason in the Contacts notice, opening Contacts so the notice is seen. A failure that arrives after the
/// window closed goes there too.
public struct AddContactWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var jidString = ""
    @State private var name = ""
    @State private var groupChoice = GroupChoice.none
    @State private var newGroupName = ""
    @State private var selectedAccountID: UUID?
    @State private var errorMessage: String?
    @State private var submission = SubmissionOpenings()
    @FocusState private var isAddressFocused: Bool

    public init() {}

    private var account: Account? {
        environment.accountService.enabledAccounts.first { $0.id == selectedAccountID }
    }

    private var groups: [String]? {
        groupChoice.groups(current: [], newGroupName: newGroupName)
    }

    public var body: some View {
        TaskForm(
            explanation: "They’ll get a request to share their status with you.",
            primaryTitle: "Add Contact",
            primaryIdentifier: "add-contact-button",
            isPrimaryDisabled: jidString.isEmpty || account == nil || groups == nil,
            isPrimaryInProgress: submission.isInProgress,
            errorMessage: errorMessage,
            errorIdentifier: "add-contact-error",
            primaryAction: addContact
        ) {
            TextField("Address", text: $jidString, prompt: Text(verbatim: "alice@example.com"))
                .focused($isAddressFocused)
                .accessibilityIdentifier("add-contact-jid-field")

            AccountPicker(selection: $selectedAccountID, accessibilityID: "add-contact-account-picker")

            TextField("Name", text: $name, prompt: Text("Optional"))
                .accessibilityIdentifier("add-contact-name-field")

            GroupPicker(
                choice: $groupChoice, newGroupName: $newGroupName, accountID: selectedAccountID, currentGroups: [],
                identifierPrefix: "add-contact"
            )
        }
        .defaultFocus($isAddressFocused, true)
        .containerAccessibilityIdentifier("add-contact-window")
        .enabledAccountSelection($selectedAccountID)
        // A closed window keeps its state, so each opening starts with empty fields and no add in progress.
        .onDisappear { clearFields() }
    }

    private func clearFields() {
        submission.close()
        jidString = ""
        name = ""
        groupChoice = .none
        newGroupName = ""
        errorMessage = nil
    }

    private func addContact() {
        let trimmed = jidString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let groups, let accountID = account?.id, !submission.isInProgress else { return }
        guard JIDValidation.isValidUserOrRoomJID(trimmed) else {
            errorMessage = "Invalid JID: \(trimmed)"
            return
        }
        errorMessage = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        let token = submission.begin()
        Task {
            defer { submission.finish(token) }
            do {
                let outcome = try await environment.rosterService.addContact(
                    jidString: trimmed,
                    name: trimmedName.isEmpty ? nil : trimmedName,
                    groups: groups,
                    accountID: accountID
                )
                if !outcome.isComplete {
                    contactList.presentRosterNoticeInContacts(
                        outcome.message, accountID: accountID, environment: environment, openWindow: openWindow
                    )
                }
                if submission.isCurrent(token) { dismiss() }
            } catch {
                if submission.isCurrent(token) {
                    errorMessage = error.localizedDescription
                } else {
                    contactList.presentFailureInContacts(
                        error, subject: trimmed, accountID: accountID, environment: environment, openWindow: openWindow
                    )
                }
            }
        }
    }
}
