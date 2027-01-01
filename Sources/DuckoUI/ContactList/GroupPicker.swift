import DuckoCore
import SwiftUI

/// Chooses a contact's group in a form: None, one of the account's groups, or a new group, whose name goes in the
/// field New Group… reveals. A contact in several groups starts at Multiple Groups, which keeps them all unless
/// another choice is made. Changing the account starts the choice over. A current group that no contact of the account
/// is in is listed too, so the form can start with a new group's name.
struct GroupPicker: View {
    @Environment(AppEnvironment.self) private var environment
    @Binding var choice: GroupChoice
    @Binding var newGroupName: String
    let accountID: UUID?
    let currentGroups: [String]
    /// Starts the identifiers of the picker (`<prefix>-group-picker`) and of the group name field
    /// (`<prefix>-new-group-field`).
    let identifierPrefix: String
    @FocusState private var isNewGroupNameFocused: Bool

    private var groupNames: [String] {
        Self.listedGroups(ofAccount: accountID.map { environment.rosterService.groupNames(for: $0) } ?? [], current: currentGroups)
    }

    /// The account's groups with the `current` ones it lacks sorted in among them.
    nonisolated static func listedGroups(ofAccount accountGroups: [String], current: [String]) -> [String] {
        let missing = current.filter { !accountGroups.contains($0) }
        guard !missing.isEmpty else { return accountGroups }
        return (accountGroups + missing).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        Picker("Group", selection: $choice) {
            if currentGroups.count > 1 {
                Text("Multiple Groups").tag(GroupChoice.multiple)
            }
            Text("None").tag(GroupChoice.none)
            if !groupNames.isEmpty {
                Divider()
                ForEach(groupNames, id: \.self) { name in
                    Text(verbatim: name).tag(GroupChoice.group(name))
                }
            }
            Divider()
            Text("New Group…").tag(GroupChoice.newGroup)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("\(identifierPrefix)-group-picker")
        .onChange(of: accountID) {
            choice = GroupChoice(groups: currentGroups)
            newGroupName = ""
        }
        .onChange(of: choice) {
            // The field appears with this change, so focus waits a turn until it is in the window.
            if choice == .newGroup { Task { isNewGroupNameFocused = true } }
        }

        if choice == .newGroup {
            TextField("Group Name", text: $newGroupName)
                .focused($isNewGroupNameFocused)
                .accessibilityIdentifier("\(identifierPrefix)-new-group-field")
        }
    }
}
