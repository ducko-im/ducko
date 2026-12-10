import DuckoCore
import SwiftUI

/// Transient state for the Contacts window, published as a focused scene value
/// so menu-bar commands can drive the window — revealing the search field and
/// presenting the contact action sheets. Mirrors the way `ChatWindowState`
/// backs the chat window's menu commands.
@MainActor @Observable
public final class ContactListWindowState {
    let preferences = ContactListPreferences()

    var rosterNotice: String?

    var searchText = ""
    var isSearching = false
    var isEditingInviteNickname = false

    var selectedRow: ContactListRow?

    var isShowingAddContact = false
    var isShowingJoinRoom = false
    var isShowingBookmarks = false
    var profileAccount: Account?
    var customStatusPreset: CustomStatusPreset?
    var activeRowSheet: ContactListRowSheet?
    var pendingRemoval: Contact?
    var pendingRoomRemoval: Conversation?

    init() {}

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

    public func addContact() {
        isShowingAddContact = true
    }

    public func joinRoom() {
        isShowingJoinRoom = true
    }

    public func showBookmarks() {
        isShowingBookmarks = true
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
        return !isSearching && !isEditingInviteNickname && !isShowingAddContact && !isShowingJoinRoom && !isShowingBookmarks
            && profileAccount == nil && customStatusPreset == nil && activeRowSheet == nil && pendingRemoval == nil && pendingRoomRemoval == nil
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
            presentRosterNotice("\(contact.jid): \(error.localizedDescription)", accountID: contact.accountID, environment: environment)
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
                presentRoomActionError(bookmarkError, room: room.jid.description, accountID: accountID, environment: environment)
            }
        } catch {
            presentRoomActionError(error, room: room.jid.description, accountID: accountID, environment: environment)
        }
    }

    /// Shows a room action's failure, or the failed bookmark update after it, in the notice banner.
    func presentRoomActionError(_ error: any Error, room: String, accountID: UUID, environment: AppEnvironment) {
        presentRosterNotice("\(room): \(error.localizedDescription)", accountID: accountID, environment: environment)
    }

    func presentRosterNotice(_ message: String, accountID: UUID, environment: AppEnvironment) {
        let account = environment.accountService.accounts.first { $0.id == accountID }
        rosterNotice = "\(account?.jid.description ?? accountID.uuidString): \(message)"
    }
}
