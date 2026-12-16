import DuckoCore
import SwiftUI

struct ContactInfoView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Bindable var state: ContactInfoWindowState
    @State private var isConfirmingBlock = false
    @State private var isConfirmingRemove = false
    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Form {
                identitySection
                noticeSection
                rosterSection
                vCardSection
            }
            .formStyle(.grouped)
            .containerAccessibilityIdentifier(AccountIndicator.qualified(
                "contact-info-window-\(state.jid)", accountID: state.ref.accountID, qualify: true, accountService: environment.accountService
            ))

            if let contact = state.contact {
                bottomRow(contact)
            }
        }
        .frame(minWidth: 380, minHeight: 480)
        .background {
            if state.isEditing { cancelEditingShortcut }
        }
        .containerAccessibilityIdentifier("contact-info-window")
        .task(id: state.ref) {
            await state.load()
        }
        .task(id: state.connectedJID) {
            await state.refreshPreApprovalSupport()
        }
        // `initial` takes a request that opened this window. A window already open is only raised, so the change
        // itself reaches it.
        .onChange(of: contactList.pendingEdit, initial: true) {
            state.takeEditRequest(from: contactList)
        }
        .onChange(of: state.contact?.id) {
            state.endEditingIfContactRemoved()
        }
        .onChange(of: state.isEditing) {
            // The field appears with this change, so focus waits a turn until it is in the window.
            if state.isEditing { Task { isNameFocused = true } }
        }
        .onChange(of: state.isSaving) {
            // The field loses the focus while the save disables it, so a save that keeps editing gives it back once
            // the field is enabled again.
            if !state.isSaving, state.isEditing { Task { isNameFocused = true } }
        }
    }

    /// Escape ends editing even when no field has the focus, as after the window comes forward again. It is a key
    /// equivalent rather than an exit command, so the window matches it wherever the focus is. The edit has no visible
    /// Cancel button, so the shortcut lives on an invisible one.
    private var cancelEditingShortcut: some View {
        Button("Cancel Editing") { state.cancelEditing() }
            .keyboardShortcut(.cancelAction)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
            .disabled(state.isSaving)
    }

    // MARK: - Identity

    private var identitySection: some View {
        Section {
            VStack(spacing: 8) {
                AvatarView(imageData: state.profile?.photoData ?? state.contact?.avatarData, name: state.displayName, size: 80)

                // A contact without a name shows their address once, as the title.
                if state.nameValue.isEmpty {
                    Text(state.jid)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                } else {
                    Text(state.displayName)
                        .font(.title3.weight(.semibold))

                    Text(state.jid)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                HStack(spacing: 4) {
                    PresenceIndicator(display: state.presenceDisplay)
                    Text(state.statusMessage ?? state.presenceDisplay.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Notice

    @ViewBuilder
    private var noticeSection: some View {
        if let notice = state.rosterNotice {
            Section {
                // While editing, Escape cancels the edit instead.
                DismissibleBanner(message: notice, dismissalLabel: "Dismiss notice", dismissalShortcut: state.isEditing ? nil : .cancelAction) {
                    state.rosterNotice = nil
                }
                .containerAccessibilityIdentifier("contact-info-roster-notice")
            }
        }
    }

    // MARK: - In Your Contacts

    @ViewBuilder
    private var rosterSection: some View {
        if let contact = state.contact, let sharing = state.statusSharing {
            Section {
                nameRow
                groupRow(contact)
                statusRows(sharing)
                LabeledContent("Notifications") {
                    Text(state.notificationsLabel)
                        .accessibilityIdentifier("contact-info-notifications")
                }
            } header: {
                HStack {
                    Text("In Your Contacts")
                    Spacer()
                    editButton
                }
            }
        }
    }

    private var editButton: some View {
        Button(state.isEditing ? "Done" : "Edit…") {
            if state.isEditing {
                Task { await state.saveEdits() }
            } else {
                state.beginEditing()
            }
        }
        .keyboardShortcut(state.isEditing ? .defaultAction : nil)
        .disabled(state.isEditing && (state.draftGroups == nil || state.isSaving))
        .accessibilityIdentifier("contact-info-edit")
        // The label's text, not the bezel, ends where the values end, so the bezel reaches the card edge.
        .padding(.trailing, -10)
    }

    @ViewBuilder
    private var nameRow: some View {
        if state.isEditing {
            TextField("Name", text: $state.draftName, prompt: Text("Optional"))
                .focused($isNameFocused)
                // The draft holds still until the save is answered, so the answer is about what the field shows.
                .disabled(state.isSaving)
                .accessibilityIdentifier("contact-info-name-field")
                .onSubmit { Task { await state.saveEdits() } }
        } else {
            LabeledContent("Name") {
                Text(state.nameValue)
                    .accessibilityIdentifier("contact-info-name")
            }
        }
    }

    @ViewBuilder
    private func groupRow(_ contact: Contact) -> some View {
        if state.isEditing {
            GroupPicker(
                choice: $state.draftGroupChoice, newGroupName: $state.draftNewGroupName, accountID: state.ref.accountID,
                currentGroups: state.editingContact?.groups ?? [], identifierPrefix: "contact-info"
            )
            .disabled(state.isSaving)
        } else {
            LabeledContent("Group") {
                Text(contact.groups.isEmpty ? "None" : contact.groups.joined(separator: ", "))
                    .accessibilityIdentifier("contact-info-group")
                    // A one-line value row is shorter than the Group pop-up's row while editing. At this height the
                    // two rows are equally tall (measured on macOS 27), so the rows below keep their places when
                    // editing begins and ends.
                    .frame(minHeight: 19)
            }
        }
    }

    @ViewBuilder
    private func statusRows(_ sharing: StatusSharing) -> some View {
        // The lines sit under the row rather than in its label, whose column ends where the value begins.
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent("Status") {
                Text(sharing.label)
                    .accessibilityIdentifier("contact-info-status")
            }
            if !sharing.lines.isEmpty {
                Text(sharing.lines.joined(separator: "\n"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("contact-info-status-lines")
            }
        }

        if sharing.offersAskToSee || sharing.offersShareStatus {
            HStack {
                Spacer()
                if sharing.offersAskToSee {
                    Button("Ask to See Their Status") {
                        Task { await state.askToSee() }
                    }
                    .accessibilityIdentifier("contact-info-ask-to-see")
                }
                if sharing.offersShareStatus {
                    Button("Share My Status") {
                        Task { await state.shareStatus() }
                    }
                    .accessibilityIdentifier("contact-info-share-status")
                }
            }
        }
    }

    // MARK: - Profile

    @ViewBuilder
    private var vCardSection: some View {
        if state.isLoadingProfile {
            Section("Profile") {
                ProgressView()
            }
        } else if let profile = state.profile {
            let rows = profileRows(profile)
            if !rows.isEmpty {
                Section("Profile") {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        LabeledContent(row.label, value: row.value)
                    }
                }
            }
        } else if let error = state.profileError {
            Section("Profile") {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Block and Remove

    private func bottomRow(_ contact: Contact) -> some View {
        HStack {
            Button {
                if contact.isBlocked {
                    Task { await state.setBlocked(false) }
                } else {
                    isConfirmingBlock = true
                }
            } label: {
                Text(joiningLines: contact.isBlocked ? "Unblock \(state.displayName)" : "Block \(state.displayName)…")
                    .singleLine()
            }
            .accessibilityIdentifier(contact.isBlocked ? "contact-info-unblock" : "contact-info-block")

            Spacer()

            Button("Remove from Contacts…") {
                isConfirmingRemove = true
            }
            .fixedSize()
            // A push button draws its bezel in a light shade of its label's color, while a tint on it or on a
            // bordered button leaves the bezel nearly invisible.
            .foregroundStyle(.red)
            .accessibilityIdentifier("contact-info-remove")
            .disabled(state.isRemoving)
        }
        .taskButtonRowPadding()
        .blockConfirmation(
            isPresented: $isConfirmingBlock, presenting: contact, confirmIdentifier: "contact-info-block-confirm"
        ) { _ in
            Task { await state.setBlocked(true) }
        }
        .confirmationDialog("Remove \(state.displayName)?", isPresented: $isConfirmingRemove, titleVisibility: .visible) {
            Button("Remove Contact", role: .destructive) {
                Task { await state.remove() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Helpers

    private func profileRows(_ profile: ProfileInfo) -> [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if let fullName = profile.fullName, !fullName.isEmpty { rows.append(("Full Name", fullName)) }
        for email in profile.emails where !email.address.isEmpty {
            rows.append(("Email", email.address))
        }
        for tel in profile.telephones where !tel.number.isEmpty {
            rows.append(("Phone", tel.number))
        }
        if let org = profile.organization, !org.isEmpty { rows.append(("Organization", org)) }
        if let title = profile.title, !title.isEmpty { rows.append(("Title", title)) }
        if let role = profile.role, !role.isEmpty { rows.append(("Role", role)) }
        if let url = profile.url, !url.isEmpty { rows.append(("URL", url)) }
        if let birthday = profile.birthday, !birthday.isEmpty { rows.append(("Birthday", birthday)) }
        if let note = profile.note, !note.isEmpty { rows.append(("Note", note)) }
        return rows
    }
}
