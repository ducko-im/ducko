import DuckoCore
import Logging
import SwiftUI

private let log = Logger(label: "im.ducko.ui.contactinfo")

/// Backs a Contact Info window. The contact, its pending requests and the account's connection are read live from the
/// services, so roster pushes, requests and reconnects show while the window is open.
@MainActor @Observable
public final class ContactInfoWindowState {
    let ref: ContactInfoRef
    var profile: ProfileInfo?
    var isLoadingProfile = false
    var profileError: String?
    var rosterNotice: String?
    var isRemoving = false

    private(set) var isEditing = false
    private(set) var isSaving = false
    var draftName = ""
    var draftGroupChoice = GroupChoice.none
    var draftNewGroupName = ""
    /// The contact the edit is for: as editing began, or the roster's copy of that same contact after a save was
    /// refused, failed or only partly confirmed. The roster refuses a save once the contact is removed or replaced, or
    /// holds a name and groups matching neither this contact's nor the draft's.
    private(set) var editingContact: Contact?
    /// The Name and Group values Ducko put in the fields, as editing began or as a refused save last moved them. A
    /// field still holding its value is one the user left alone. Nil once a failed save found the user had changed
    /// the field: it stays theirs for the rest of the edit, even if they later type back the value it started with.
    /// Kept apart from `editingContact`, which moves with every refusal.
    private var seededName: String?
    private var seededGroupChoice: GroupChoice?

    private var preApprovalSupport: PreApprovalSupport?

    private let environment: AppEnvironment

    /// Whether the server the account was connected as `connectedJID` can share your status before a contact asks.
    private struct PreApprovalSupport {
        let connectedJID: String
        let isSupported: Bool
    }

    init(ref: ContactInfoRef, environment: AppEnvironment) {
        self.ref = ref
        self.environment = environment
    }

    // MARK: - Computed

    var jid: String {
        ref.jid
    }

    var contact: Contact? {
        environment.rosterService.contact(jidString: ref.jid, accountID: ref.accountID)
    }

    var displayName: String {
        contact?.displayName ?? ref.jid
    }

    /// The contact's roster name as the Name row shows it: the private alias when set, else the server name. Never the
    /// address that `displayName` falls back to.
    var nameValue: String {
        contact.map(Self.nameSeed) ?? ""
    }

    var presenceDisplay: ContactPresenceDisplay {
        guard let contact else { return .unknown }
        return ContactPresenceDisplay.resolve(for: contact, presenceService: environment.presenceService)
    }

    var statusMessage: String? {
        contact.flatMap { environment.presenceService.statusMessage(for: $0.jid) }
    }

    var hasInboundRequest: Bool {
        environment.presenceService.pendingSubscriptionRequests(accountID: ref.accountID).contains { $0.description == ref.jid }
    }

    /// The address the account is connected as, nil while it is not connected. A new value means a new session, whose
    /// server may differ in what it supports.
    var connectedJID: String? {
        guard case let .connected(jid) = environment.accountService.connectionStates[ref.accountID] else { return nil }
        return jid.description
    }

    /// Nil while the account is not connected, or until `refreshPreApprovalSupport()` has read the current session.
    var supportsPreApproval: Bool? {
        guard let connectedJID, let preApprovalSupport, preApprovalSupport.connectedJID == connectedJID else { return nil }
        return preApprovalSupport.isSupported
    }

    var statusSharing: StatusSharing? {
        contact.map { StatusSharing(contact: $0, hasInboundRequest: hasInboundRequest, supportsPreApproval: supportsPreApproval) }
    }

    var notificationsLabel: String {
        let isMuted = environment.chatService.openConversations.contains {
            $0.isDirectChat && $0.jid.description == ref.jid && $0.accountID == ref.accountID && $0.isMuted
        }
        return isMuted ? "Muted" : "On"
    }

    /// The groups the edit saves, nil while New Group… has no name yet.
    var draftGroups: [String]? {
        draftGroupChoice.groups(current: editingContact?.groups ?? [], newGroupName: draftNewGroupName)
    }

    // MARK: - Lifecycle

    func load() async {
        isLoadingProfile = true
        profileError = nil
        defer { isLoadingProfile = false }

        do {
            profile = try await environment.profileService.fetchProfile(for: ref.jid, accountID: ref.accountID)
        } catch {
            profileError = error.localizedDescription
            // Keep the JID-bearing error at debug; warning logs must stay free of JIDs.
            log.warning("Failed to fetch peer profile")
            log.debug("Peer profile fetch error: \(error)")
        }
    }

    /// Reads whether the current session's server can pre-approve. Run again whenever `connectedJID` changes.
    func refreshPreApprovalSupport() async {
        guard let connectedJID else {
            preApprovalSupport = nil
            return
        }
        let isSupported = await environment.rosterService.supportsPreApproval(accountID: ref.accountID)
        // A reconnect during the read would otherwise label the new session with the old server's answer.
        guard self.connectedJID == connectedJID else { return }
        preApprovalSupport = PreApprovalSupport(connectedJID: connectedJID, isSupported: isSupported)
    }

    /// Starts editing when the contact list asked to edit this window's contact, and clears the request. A request for
    /// a contact no longer in the roster is cleared without effect.
    func takeEditRequest(from contactList: ContactListWindowState) {
        guard contactList.pendingEdit == ref else { return }
        contactList.pendingEdit = nil
        beginEditing()
    }

    // MARK: - Actions

    func shareStatus() async {
        do {
            _ = try await environment.rosterService.shareStatus(jidString: ref.jid, accountID: ref.accountID)
        } catch {
            presentFailure(error)
        }
    }

    func askToSee() async {
        do {
            try await environment.rosterService.requestSubscription(jidString: ref.jid, accountID: ref.accountID)
        } catch {
            presentFailure(error)
        }
    }

    /// Does nothing while a save awaits its answer, whose draft stays as submitted.
    func beginEditing() {
        guard let contact, !isSaving else { return }
        editingContact = contact
        draftName = Self.nameSeed(contact)
        draftGroupChoice = GroupChoice(groups: contact.groups)
        draftNewGroupName = ""
        seededName = draftName
        seededGroupChoice = draftGroupChoice
        isEditing = true
    }

    /// Does nothing while a save awaits its answer, which ends editing itself once the roster matches.
    func cancelEditing() {
        guard !isSaving else { return }
        endEditing()
    }

    /// Saves the name and group to the server's roster and clears the private alias once the roster matches. A save
    /// that fails, only partly confirms, or finds the contact changed since editing began says why in the notice. It
    /// stays in edit mode unless the roster no longer lists the contact. `adoptCurrentContact()` says what the next
    /// Done saves. The draft can't change until the save is answered, so the edit that ends is the one that was saved.
    func saveEdits() async {
        guard let editingContact, let groups = draftGroups, !isSaving else { return }
        let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        defer { isSaving = false }
        do {
            let outcome = try await environment.rosterService.updateContact(
                editingContact, name: trimmedName.isEmpty ? nil : trimmedName, groups: groups, clearsAlias: true, accountID: ref.accountID
            )
            guard outcome.isComplete else {
                rosterNotice = ContactListWindowState.notice(outcome.message, accountID: ref.accountID, environment: environment)
                afterFailedSave()
                return
            }
            rosterNotice = nil
            endEditing()
        } catch {
            presentFailure(error)
            afterFailedSave()
        }
    }

    /// Ends an edit whose contact the roster no longer lists and says so in the notice, since the fields and Done leave
    /// with the contact. A save waiting for its answer ends the edit itself once answered.
    func endEditingIfContactRemoved() {
        guard isEditing, !isSaving, contact == nil else { return }
        endEditing()
        presentFailure(RosterCommandError(
            operation: .update, accountID: ref.accountID, jid: ref.jid, status: .notSent, detail: "The contact was removed in the meantime"
        ))
    }

    /// Runs after any failed save, including a local failure after the server confirmed it, since the roster may hold
    /// the save by now. It adopts the roster's current contact, or ends an edit whose contact is gone, keeping the
    /// notice the failure set.
    private func afterFailedSave() {
        guard contact != nil else {
            endEditing()
            return
        }
        adoptCurrentContact()
    }

    /// Takes what the user confirmed rather than flipping the current state, so a block confirmed after another
    /// device blocked the contact never unblocks them.
    func setBlocked(_ isBlocked: Bool) async {
        do {
            if isBlocked {
                try await environment.rosterService.blockContact(jidString: ref.jid, accountID: ref.accountID)
            } else {
                try await environment.rosterService.unblockContact(jidString: ref.jid, accountID: ref.accountID)
            }
        } catch {
            presentFailure(error)
        }
    }

    func remove() async {
        guard let contact, !isRemoving else { return }
        isRemoving = true
        defer { isRemoving = false }
        do {
            let outcome = try await environment.rosterService.removeContact(contact, accountID: ref.accountID)
            rosterNotice = outcome.isComplete ? nil : ContactListWindowState.notice(outcome.message, accountID: ref.accountID, environment: environment)
        } catch {
            presentFailure(error)
        }
    }

    /// After a refused, failed or partly confirmed save, takes the roster's current copy of the contact as the one the
    /// edit is for, so the next Done saves the draft over what the roster now holds. A field the user left alone takes
    /// another device's change to it. For Name that is the server name, even when the field showed the private alias,
    /// which no roster change touches. A field the user changed keeps their value through any number of refusals. A
    /// contact replaced by a new one at the same address is never taken, so every Done is refused until the user
    /// cancels and edits again.
    private func adoptCurrentContact() {
        guard let contact, let editingContact, contact.id == editingContact.id else { return }
        if draftName != seededName { seededName = nil }
        if draftGroupChoice != seededGroupChoice { seededGroupChoice = nil }
        if seededName != nil, contact.name != editingContact.name {
            draftName = contact.name ?? ""
            seededName = draftName
        }
        if seededGroupChoice != nil, Set(contact.groups) != Set(editingContact.groups) {
            draftGroupChoice = GroupChoice(groups: contact.groups)
            seededGroupChoice = draftGroupChoice
        }
        self.editingContact = contact
    }

    private static func nameSeed(_ contact: Contact) -> String {
        contact.localAlias ?? contact.name ?? ""
    }

    private func endEditing() {
        isEditing = false
        editingContact = nil
    }

    private func presentFailure(_ error: any Error) {
        rosterNotice = ContactListWindowState.failureNotice(error, subject: ref.jid, accountID: ref.accountID, environment: environment)
    }
}
