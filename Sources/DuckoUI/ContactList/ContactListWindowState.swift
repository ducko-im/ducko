import DuckoCore
import SwiftUI

/// State for the Contacts window. The app owns it and it outlives the window, so other
/// windows can leave a notice in it and commands such as Edit Profile reach it while
/// Contacts is closed. It is also published as a focused scene value for commands that
/// act on the focused Contacts window, such as revealing the search field.
@MainActor @Observable
public final class ContactListWindowState {
    let preferences = ContactListPreferences()

    var rosterNotice: String?

    var searchText = ""
    var isSearching = false
    var isEditingInviteNickname = false

    var selectedRow: ContactListRow?

    var profileAccount: Account?
    var activeRowSheet: ContactListRowSheet?
    /// A contact whose Contact Info should open in edit mode, asked for by the contact's Rename….
    var pendingEdit: ContactInfoRef?
    var pendingRemoval: Contact?
    var pendingBlock: Contact?
    var pendingRoomRemoval: Conversation?

    public init() {}

    public func toggleSearch() {
        if isSearching {
            endSearch()
        } else {
            isSearching = true
        }
    }

    public func endSearch() {
        isSearching = false
        searchText = ""
    }

    public func editProfile(of account: Account) {
        profileAccount = account
    }

    // MARK: - Contact Commands

    /// The selected row as a command target, resolving a contact row to the live roster contact.
    public func commandTarget(in environment: AppEnvironment) -> ContactCommandTarget? {
        guard let row = selectedRow, let chatKey = row.selectionKey else { return nil }
        switch row {
        case .header:
            return nil
        case let .contact(_, rowContact, _):
            guard let contact = environment.rosterService.contact(jidString: rowContact.jid.description, accountID: rowContact.accountID) else {
                return nil
            }
            let conversation = environment.chatService.openConversations.first {
                $0.jid == contact.jid && $0.accountID == contact.accountID
            }
            return ContactCommandTarget(
                contactInfoRef: ContactInfoRef(accountID: contact.accountID, jid: contact.jid.description),
                transcriptRef: ConversationRef(contact: contact, openConversation: conversation),
                chatKey: chatKey,
                contact: contact
            )
        case let .room(_, room):
            return ContactCommandTarget(
                contactInfoRef: nil,
                transcriptRef: ConversationRef(conversation: room),
                chatKey: chatKey,
                contact: nil
            )
        }
    }

    /// False while search, the invite nickname field, or any Contacts sheet has the keyboard, so ⌘⌫ keeps editing
    /// text there.
    public var canRemoveSelectedContact: Bool {
        guard case .contact? = selectedRow else { return false }
        return !isSearching && !isEditingInviteNickname
            && profileAccount == nil && activeRowSheet == nil && pendingRemoval == nil && pendingBlock == nil
            && pendingRoomRemoval == nil
    }

    public func removeSelectedContact(in environment: AppEnvironment) {
        guard let contact = commandTarget(in: environment)?.contact else { return }
        requestRemoval(of: contact)
    }

    func requestRemoval(of contact: Contact) {
        pendingRemoval = contact
    }

    /// Removes `contact` after the user confirmed. Takes the contact rather than reading `pendingRemoval`, which the
    /// dialog's dismissal clears before this runs.
    func confirmRemoval(_ contact: Contact, environment: AppEnvironment) async {
        do {
            let outcome = try await environment.rosterService.removeContact(contact, accountID: contact.accountID)
            if !outcome.isComplete { presentRosterNotice(outcome.message, accountID: contact.accountID, environment: environment) }
        } catch {
            presentFailure(error, subject: contact.jid.description, accountID: contact.accountID, environment: environment)
        }
    }

    func requestBlock(of contact: Contact) {
        pendingBlock = contact
    }

    /// Blocks or unblocks `contact`, reporting a failure in the notice banner. Takes what the user chose rather than
    /// flipping the current state, so a block confirmed after another device blocked the contact never unblocks them.
    func setBlocked(_ isBlocked: Bool, contact: Contact, environment: AppEnvironment) async {
        let jid = contact.jid.description
        do {
            if isBlocked {
                try await environment.rosterService.blockContact(jidString: jid, accountID: contact.accountID)
            } else {
                try await environment.rosterService.unblockContact(jidString: jid, accountID: contact.accountID)
            }
        } catch {
            presentFailure(error, subject: jid, accountID: contact.accountID, environment: environment)
        }
    }

    /// Changes the groups of `snapshot`, the contact as the user saw them when the action began. A refusal, a failure
    /// or an incomplete outcome shows in the notice banner.
    func regroupReporting(_ snapshot: Contact, change: RosterGroupChange, environment: AppEnvironment) async {
        do {
            let outcome = try await environment.rosterService.regroup(snapshot, change: change)
            if !outcome.isComplete { presentRosterNotice(outcome.message, accountID: snapshot.accountID, environment: environment) }
        } catch {
            presentFailure(error, subject: snapshot.jid.description, accountID: snapshot.accountID, environment: environment)
        }
    }

    func requestRoomRemoval(of room: Conversation) {
        pendingRoomRemoval = room
    }

    /// Removes `room` from the list after the user chose whether to keep its history. Takes the room rather than
    /// reading `pendingRoomRemoval`, which the dialog's dismissal clears before this runs.
    func confirmRoomRemoval(_ room: Conversation, includeHistory: Bool, environment: AppEnvironment) async {
        guard let accountID = room.accountID else { return }
        await runRoomAction(on: room, accountID: accountID, environment: environment) {
            try await environment.removeRoomFromList(room.jid, accountID: accountID, includeHistory: includeHistory)
        }
    }

    /// Runs a room action, reporting its failure, or its failed bookmark update, in the notice banner.
    func runRoomAction(
        on room: Conversation, accountID: UUID, environment: AppEnvironment, _ action: @MainActor () async throws -> RoomActionOutcome
    ) async {
        do {
            if let bookmarkError = try await action().bookmarkError {
                presentFailure(bookmarkError, subject: room.jid.description, accountID: accountID, environment: environment)
            }
        } catch {
            presentFailure(error, subject: room.jid.description, accountID: accountID, environment: environment)
        }
    }

    /// Shows the failure of an action on `subject` in the notice banner, as `failureNotice` words it.
    func presentFailure(_ error: any Error, subject: String, accountID: UUID, environment: AppEnvironment) {
        rosterNotice = Self.failureNotice(error, subject: subject, accountID: accountID, environment: environment)
    }

    func presentRosterNotice(_ message: String, accountID: UUID, environment: AppEnvironment) {
        rosterNotice = Self.notice(message, accountID: accountID, environment: environment)
    }

    /// Shows the failure in the notice banner, as `presentFailure` does, and opens Contacts so it is seen, for a window
    /// that can no longer show it itself.
    func presentFailureInContacts(
        _ error: any Error, subject: String, accountID: UUID, environment: AppEnvironment, openWindow: OpenWindowAction
    ) {
        presentFailure(error, subject: subject, accountID: accountID, environment: environment)
        openWindow(id: "contacts")
    }

    /// Shows `message` in the notice banner, as `presentRosterNotice` does, and opens Contacts so it is seen.
    func presentRosterNoticeInContacts(_ message: String, accountID: UUID, environment: AppEnvironment, openWindow: OpenWindowAction) {
        presentRosterNotice(message, accountID: accountID, environment: environment)
        openWindow(id: "contacts")
    }

    // MARK: - Notice Text

    /// A notice about an account's contact or room, as Contacts and Contact Info show it: the account, then `message`.
    static func notice(_ message: String, accountID: UUID, environment: AppEnvironment) -> String {
        let account = environment.accountService.accounts.first { $0.id == accountID }
        return "\(account?.jid.description ?? accountID.uuidString): \(message)"
    }

    /// The notice for an action on `subject`, such as a contact's or room's address, that failed with `error`.
    static func failureNotice(_ error: any Error, subject: String, accountID: UUID, environment: AppEnvironment) -> String {
        notice("\(subject): \(error.localizedDescription)", accountID: accountID, environment: environment)
    }
}
