import DuckoCore
import SwiftUI

/// Backs a room's Settings window: the room's configuration form, everyone with a role, and the role changes the user
/// has picked but not sent. No change reaches the server until Save or Destroy, except that a room this app just created
/// is unlocked with the server's defaults when the window is cancelled or closed while nothing runs.
///
/// Save, Destroy and closing the window each take `completion` before their first suspension, so only one runs, and the
/// window's controls stay disabled while it does. The window can't be closed while Save or Destroy runs.
@MainActor @Observable
public final class RoomSettingsWindowState {
    enum Completion {
        case saving
        case finishing
        case destroying
    }

    /// A role change waiting for Save. Removing a role is its own case, so that a dictionary of changes never holds a
    /// `nil` it would read as no change.
    enum StagedRole: Hashable {
        case set(RoomAffiliation)
        case remove

        var target: RoomAffiliation {
            switch self {
            case let .set(affiliation): affiliation
            case .remove: .none
            }
        }
    }

    /// One person in the Members list, with the role the pop-up shows.
    struct MemberRow: Identifiable {
        var id: String {
            jid
        }

        let jid: String
        let name: String?
        let selection: StagedRole
        /// Whether Save will take the person's role away.
        let isRemoved: Bool
    }

    let ref: RoomSettingsRef

    var form = DataFormInfo()
    /// Whether the user edited or removed the password, so it goes out with the configuration.
    var isSecretTouched = false
    private(set) var isLoading = true
    private(set) var configError: String?
    private(set) var membersError: String?
    /// Why the last Save or Destroy failed while the window was open.
    private(set) var actionError: String?

    /// The server's roles, keyed by canonical bare JID.
    private(set) var baseline: [String: RoomAffiliation] = [:]
    /// The role changes not yet sent, keyed by canonical bare JID.
    private(set) var staged: [String: StagedRole] = [:]
    private var nicknames: [String: String] = [:]
    var newAddress = ""
    private(set) var addressError: String?
    /// The row the last Add brought into view.
    private(set) var selectedMemberJID: String?

    /// The configuration this window last submitted, so a retried Save sends it again only when it changed.
    private(set) var submittedConfig: DataFormInfo?
    private(set) var completion: Completion?
    /// Set by the window's `onDisappear`: a failure from then on can no longer show in the window.
    var windowClosed = false

    private var loadGeneration = 0
    private let environment: AppEnvironment
    private let dismiss: () -> Void
    private let reportLateFailure: (any Error) -> Void

    init(
        ref: RoomSettingsRef,
        environment: AppEnvironment,
        dismiss: @escaping () -> Void,
        reportLateFailure: @escaping (any Error) -> Void
    ) {
        self.ref = ref
        self.environment = environment
        self.dismiss = dismiss
        self.reportLateFailure = reportLateFailure
    }

    // MARK: - Computed

    /// Read live, never copied: Save, Cancel and closing the window act on the mark as it stands when they run.
    var isRoomNewlyCreated: Bool {
        environment.chatService.isRoomNewlyCreated(jidString: ref.roomJID, accountID: ref.accountID)
    }

    var isBusy: Bool {
        completion != nil
    }

    /// Whether Save or Destroy is running, so the window stays open until its outcome can show there.
    var isWriting: Bool {
        switch completion {
        case .saving, .destroying: true
        case .finishing, nil: false
        }
    }

    var canSave: Bool {
        !isLoading && configError == nil && !isBusy && form.roomEditorValidationForm.hasRequiredValues
    }

    var roomName: String {
        environment.chatService.roomTitle(forRoomJIDString: ref.roomJID, accountID: ref.accountID)
    }

    /// The history field the "New arrivals see" row edits: the standard one when the server sends it, else Prosody's.
    var historyFieldID: RoomConfigField.FieldID? {
        (form.field(.maxhistoryfetch) ?? form.field(.defaulthistorymessages))?.id
    }

    /// The editable fields no row of their own shows, in the server's order and under its labels. A lone password
    /// requirement, without a password field to go with it, is one of them, and so is the second history field when
    /// the server sends both.
    var moreOptionsFieldIDs: [RoomConfigField.FieldID] {
        let hasSecretField = form.field(.roomsecret) != nil
        let historyFieldID = historyFieldID
        return form.fields.filter { field in
            guard field.isUserEditable else { return false }
            switch field.option {
            case nil:
                return true
            case .passwordprotectedroom:
                return !hasSecretField
            case .maxhistoryfetch, .defaulthistorymessages:
                return field.id != historyFieldID
            case .roomname, .roomdesc, .lang, .publicroom, .persistentroom, .membersonly, .roomsecret, .whois, .allowpm,
                 .changesubject, .allowinvites, .moderatedroom, .roomowners, .roomadmins:
                return false
            }
        }.map(\.id)
    }

    /// The typed address without surrounding whitespace, as Add takes it.
    var trimmedNewAddress: String {
        newAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everyone with a role, by rank and then address, then the addresses added since, with any picked change shown.
    var memberRows: [MemberRow] {
        let listed = baseline.sorted { ($0.value.sortPriority, $0.key) < ($1.value.sortPriority, $1.key) }.map { jid, role in
            let change = staged[jid]
            return MemberRow(jid: jid, name: name(of: jid), selection: change ?? .set(role), isRemoved: change == .remove)
        }
        let added = staged.filter { baseline[$0.key] == nil }.sorted { $0.key < $1.key }.map { jid, change in
            MemberRow(jid: jid, name: name(of: jid), selection: change, isRemoved: false)
        }
        return listed + added
    }

    // MARK: - Loading

    /// Loads the form and everyone's roles at once, dropping every unsent change.
    func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        staged = [:]
        submittedConfig = nil
        isSecretTouched = false
        actionError = nil
        addressError = nil
        selectedMemberJID = nil

        async let config = fetchConfig()
        async let members = fetchMembers()
        let (configResult, membersResult) = await (config, members)
        guard generation == loadGeneration else { return }

        switch configResult {
        case let .success(loaded):
            form = loaded
            configError = nil
        case let .failure(error):
            form = DataFormInfo()
            configError = error.localizedDescription
        }
        switch membersResult {
        case let .success(items):
            baseline = Dictionary(items.map { (Self.canonical($0.jidString), $0.affiliation) }) { first, _ in first }
            nicknames = Dictionary(items.compactMap { item in item.nickname.map { (Self.canonical(item.jidString), $0) } }) { first, _ in first }
            membersError = nil
        case let .failure(error):
            baseline = [:]
            nicknames = [:]
            membersError = error.localizedDescription
        }
        isLoading = false
    }

    /// Reloads when the room was created again while the window was open, as after a drop let the server remove it.
    func newlyCreatedMarkChanged(from wasSet: Bool, to isSet: Bool) async {
        guard !wasSet, isSet, !isBusy else { return }
        await load()
    }

    // MARK: - Password

    /// The password the Password row shows: the one typed, else the server's, else none.
    var password: String {
        form.field(.roomsecret)?.values.first ?? ""
    }

    /// Sets the room's password as typed into the Password row, with the password requirement on for a password and
    /// off for none.
    func setPassword(_ password: String) {
        guard password != self.password else { return }
        form.setRoomSecret(password)
        isSecretTouched = true
    }

    /// Takes away a password the server did not send back, which the Password row shows empty.
    func removePassword() {
        form.setRoomSecret("")
        isSecretTouched = true
    }

    // MARK: - Members

    /// Picks a role in a person's pop-up. Picking their current role drops the change, and Remove on an address added
    /// since loading drops the address.
    func pick(_ role: StagedRole, for jid: String) {
        if let current = baseline[jid] {
            staged[jid] = role == .set(current) ? nil : role
        } else {
            staged[jid] = role == .remove ? nil : role
        }
    }

    /// Adds the typed address as a Member. An address already listed is brought into view instead.
    func addAddress() {
        let typed = trimmedNewAddress
        guard !typed.isEmpty else { return }
        guard JIDValidation.isValidUserOrRoomJID(typed), let jid = JIDValidation.normalizedBareJID(typed) else {
            addressError = "Invalid address: \(typed)"
            return
        }
        addressError = nil
        newAddress = ""
        if baseline[jid] == nil, staged[jid] == nil {
            staged[jid] = .set(.member)
        }
        selectedMemberJID = jid
    }

    // MARK: - Actions

    /// Submits the configuration, then each role change, granting roles before taking any away and changing the
    /// user's own role last, so the user keeps the authority to send the rest. The first failure stops the run and
    /// leaves the changes not yet sent waiting for the next Save.
    func save() async {
        guard completion == nil, canSave else { return }
        completion = .saving
        actionError = nil

        let submission = form.roomEditorSubmission(untouchedSecret: !isSecretTouched)
        if isRoomNewlyCreated || submittedConfig.map({ !Self.sameValues($0, submission) }) ?? true {
            do {
                try await environment.chatService.submitRoomConfig(jidString: ref.roomJID, fields: submission.fields, accountID: ref.accountID)
                submittedConfig = submission
            } catch {
                fail(error)
                return
            }
        }

        for (jid, target) in orderedChanges() {
            do {
                try await environment.chatService.setAffiliation(jidString: jid, inRoomJIDString: ref.roomJID, to: target, accountID: ref.accountID)
            } catch {
                fail(RoomSettingsFailure.roleChange(address: jid, error))
                return
            }
            staged[jid] = nil
            baseline[jid] = target == .none ? nil : target
        }
        close()
    }

    /// Cancel, or closing the window. A room this app just created is unlocked with the server's defaults, after the
    /// window is gone. A Save or Destroy still running owns the outcome instead, so the room is never unlocked with the
    /// server's defaults behind it.
    func finishWithoutSaving() async {
        guard completion == nil else { return }
        completion = .finishing
        dismiss()
        guard isRoomNewlyCreated else { return }
        do {
            try await environment.chatService.submitRoomConfig(jidString: ref.roomJID, fields: [], accountID: ref.accountID)
        } catch {
            reportLateFailure(error)
        }
    }

    /// Destroys the room for everyone, and deletes its chat history on this Mac or only takes the room off the list. A
    /// failure after the destroy closes the window all the same and shows in Contacts, since the room is gone and
    /// pressing Destroy again could only fail.
    func destroy(includeHistory: Bool) async {
        guard completion == nil else { return }
        completion = .destroying
        actionError = nil
        let outcome: RoomActionOutcome
        do {
            outcome = try await environment.destroyRoom(
                jidString: ref.roomJID, reason: nil, accountID: ref.accountID, includeHistory: includeHistory
            )
        } catch {
            fail(error)
            return
        }
        close()
        guard outcome.bookmarkError != nil || outcome.historyError != nil else { return }
        reportLateFailure(RoomSettingsFailure.destroyedRoom(
            bookmark: outcome.bookmarkError, history: outcome.historyError, includeHistory: includeHistory
        ))
    }

    // MARK: - Helpers

    /// Closes the window after a Save or Destroy that went through. The write's claim gives way to `.finishing` first:
    /// the window refuses to close while a write runs, and the close that follows must not unlock the room.
    private func close() {
        completion = .finishing
        dismiss()
    }

    /// Shows a failed Save or Destroy in the window and lets the user try again. Once the window is gone, it reports
    /// the failure in Contacts instead. A room still waiting for its configuration stays locked: the server's defaults
    /// could open a room the user meant to restrict, or keep one they meant to destroy.
    private func fail(_ error: any Error) {
        guard windowClosed else {
            actionError = error.localizedDescription
            completion = nil
            return
        }
        reportLateFailure(error)
    }

    /// The staged changes in the order Save sends them: every raise, then every lowering, each by the rank it moves
    /// to, and any change to the user's own role last.
    func orderedChanges() -> [(jid: String, target: RoomAffiliation)] {
        let ownJID = environment.accountService.accounts.first { $0.id == ref.accountID }?.jid.description
        let changes = staged.map { (jid: $0.key, target: $0.value.target) }
        func isRaise(_ change: (jid: String, target: RoomAffiliation)) -> Bool {
            change.target.sortPriority < (baseline[change.jid] ?? .none).sortPriority
        }
        return changes.sorted { lhs, rhs in
            let lhsKey = (lhs.jid == ownJID ? 2 : isRaise(lhs) ? 0 : 1, lhs.target.sortPriority)
            let rhsKey = (rhs.jid == ownJID ? 2 : isRaise(rhs) ? 0 : 1, rhs.target.sortPriority)
            return (lhsKey.0, lhsKey.1, lhs.jid) < (rhsKey.0, rhsKey.1, rhs.jid)
        }
    }

    private func name(of jid: String) -> String? {
        let contact = environment.rosterService.contact(jidString: jid, accountID: ref.accountID)
        return contact?.nameIfSet ?? nicknames[jid]
    }

    private func fetchConfig() async -> Result<DataFormInfo, any Error> {
        do {
            return try await .success(environment.chatService.getRoomConfig(jidString: ref.roomJID, accountID: ref.accountID))
        } catch {
            return .failure(error)
        }
    }

    private func fetchMembers() async -> Result<[RoomAffiliationItem], any Error> {
        do {
            return try await .success(environment.chatService.getAllAffiliations(inRoomJIDString: ref.roomJID, accountID: ref.accountID))
        } catch {
            return .failure(error)
        }
    }

    private static func canonical(_ jidString: String) -> String {
        JIDValidation.normalizedBareJID(jidString) ?? jidString
    }

    /// Whether two submissions carry the same fields with the same values. `DataFormInfo` is not `Equatable`.
    private static func sameValues(_ lhs: DataFormInfo, _ rhs: DataFormInfo) -> Bool {
        lhs.fields.map(\.id) == rhs.fields.map(\.id) && lhs.fields.map(\.values) == rhs.fields.map(\.values)
    }
}
