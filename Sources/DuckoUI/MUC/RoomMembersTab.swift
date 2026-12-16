import DuckoCore
import SwiftUI

/// Everyone with a role in the room, each with a pop-up to change it, and a field to add someone as a member. Changes
/// wait for Save.
struct RoomMembersTab: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var state: RoomSettingsWindowState

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                if let membersError = state.membersError {
                    Text(membersError)
                        .inlineErrorText()
                        .accessibilityIdentifier("affiliation-error")
                } else {
                    membersSection
                    addSection
                }
            }
            .formStyle(.grouped)
            .onChange(of: state.selectedMemberJID) {
                guard let jid = state.selectedMemberJID else { return }
                withAnimation(reduceMotion ? nil : .default) {
                    proxy.scrollTo(jid)
                }
            }
        }
    }

    private var membersSection: some View {
        Section {
            let rows = state.memberRows
            if rows.isEmpty {
                Text("No one has a role yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                RoomMemberRow(state: state, row: row)
                    .id(row.jid)
            }
        } header: {
            Text("People with a Role")
        } footer: {
            Text("Owners can change everything here. Admins can add and ban members. Banned people can't join.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var addSection: some View {
        Section {
            LabeledContent("Address") {
                HStack {
                    TextField("Address", text: $state.newAddress, prompt: Text(verbatim: "name@example.com"))
                        .labelsHidden()
                        .onSubmit { state.addAddress() }
                        .accessibilityIdentifier("affiliation-jid-field")

                    Button("Add") {
                        state.addAddress()
                    }
                    .disabled(state.trimmedNewAddress.isEmpty)
                    .accessibilityIdentifier("affiliation-add-button")
                }
            }

            if let addressError = state.addressError {
                Text(addressError)
                    .inlineErrorText()
                    .accessibilityIdentifier("affiliation-error")
            }
        }
    }
}

/// One person with a role: their name and address, and the pop-up that picks their role or removes it.
private struct RoomMemberRow: View {
    let state: RoomSettingsWindowState
    let row: RoomSettingsWindowState.MemberRow

    var body: some View {
        LabeledContent {
            Picker("Role of \(row.name ?? row.jid)", selection: Binding(get: { row.selection }, set: { state.pick($0, for: row.jid) })) {
                Text("Owner").tag(RoomSettingsWindowState.StagedRole.set(.owner))
                Text("Admin").tag(RoomSettingsWindowState.StagedRole.set(.admin))
                Text("Member").tag(RoomSettingsWindowState.StagedRole.set(.member))
                Text("Banned").tag(RoomSettingsWindowState.StagedRole.set(.outcast))
                Divider()
                Text("Remove").tag(RoomSettingsWindowState.StagedRole.remove)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("affiliation-role-\(row.jid)")
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(joiningLines: row.name ?? row.jid)
                    .strikethrough(row.isRemoved)
                    .singleLine()
                if row.name != nil {
                    Text(row.jid)
                        .strikethrough(row.isRemoved)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .singleLine()
                }
            }
        }
        .containerAccessibilityIdentifier("affiliation-row-\(row.jid)")
    }
}
