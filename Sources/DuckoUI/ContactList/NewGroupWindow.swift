import DuckoCore
import SwiftUI

/// The New Group window, which moves a contact into a group it names, or with Add puts them in it too. A refused or
/// failed change keeps it open with the error. A change that only partly completes closes it and leaves the reason in
/// the Contacts notice, opening Contacts so the notice is seen. A failure that arrives after the window closed goes
/// there too. After a failure the window takes the contact as the roster now lists them when its change still means
/// the same for them, so the next press can go through.
public struct NewGroupWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    private let ref: NewGroupRef
    /// The contact the change is checked against: as the menu showed them, then as `afterFailure` adopts them.
    @State private var shown: NewGroupRef
    @State private var groupName = ""
    @State private var errorMessage: String?
    @State private var submission = SubmissionOpenings()
    @FocusState private var isNameFocused: Bool

    public init(ref: NewGroupRef) {
        self.ref = ref
        _shown = State(initialValue: ref)
    }

    private var trimmedName: String {
        groupName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var liveContact: Contact? {
        environment.rosterService.contact(jidString: ref.jid, accountID: ref.accountID)
    }

    private var modeName: String {
        switch ref.mode {
        case .move: "move"
        case .add: "add"
        }
    }

    public var body: some View {
        TaskForm(
            explanation: nil,
            primaryTitle: ref.mode == .add ? "Add" : "Move",
            primaryIdentifier: "new-group-button",
            isPrimaryDisabled: trimmedName.isEmpty,
            isPrimaryInProgress: submission.isInProgress,
            errorMessage: errorMessage,
            errorIdentifier: "new-group-error",
            primaryAction: save
        ) {
            TextField("Group Name", text: $groupName)
                .focused($isNameFocused)
                .accessibilityIdentifier("new-group-field")
        }
        .defaultFocus($isNameFocused, true)
        .navigationTitle("New Group for \(liveContact?.displayName ?? ref.jid)")
        .containerAccessibilityIdentifier(AccountIndicator.qualified(
            "new-group-window-\(modeName)-\(ref.jid)", accountID: ref.accountID, qualify: true, accountService: environment.accountService
        ))
        .onDisappear { submission.close() }
    }

    private func save() {
        let name = trimmedName
        guard !name.isEmpty, !submission.isInProgress else { return }
        // A group the contact already has would make an add a no-op. A move would drop the group it began in, or every
        // other group for a move from a pinned row.
        guard !shown.groups.contains(name) else {
            errorMessage = "\(name) is already one of this contact’s groups"
            return
        }
        guard let live = liveContact else {
            errorMessage = RosterCommandError.contactRemoved(operation: .update, accountID: ref.accountID, jid: ref.jid).localizedDescription
            return
        }
        let snapshot = shown.snapshot(over: live)
        errorMessage = nil

        let token = submission.begin()
        Task {
            defer { submission.finish(token) }
            do {
                let outcome = try await environment.rosterService.regroup(snapshot, change: ref.mode.change(to: name))
                if !outcome.isComplete {
                    contactList.presentRosterNoticeInContacts(
                        outcome.message, accountID: ref.accountID, environment: environment, openWindow: openWindow
                    )
                }
                if submission.isCurrent(token) { dismiss() }
            } catch {
                if submission.isCurrent(token) {
                    errorMessage = error.localizedDescription
                    shown = shown.afterFailure(live: liveContact)
                } else {
                    contactList.presentFailureInContacts(
                        error, subject: ref.jid, accountID: ref.accountID, environment: environment, openWindow: openWindow
                    )
                }
            }
        }
    }
}
