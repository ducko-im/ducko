import DuckoCore
import SwiftUI

/// Who can join and what people can do in the room, then every other option the server sends, under its own labels,
/// in More Options.
struct RoomAccessTab: View {
    @Bindable var state: RoomSettingsWindowState
    @Binding var isMoreOptionsExpanded: Bool

    var body: some View {
        Form {
            if state.form.containsAny(of: [.membersonly, .roomsecret]) || state.historyFieldID != nil {
                Section("Joining") {
                    RoomWhoCanJoinRow(form: $state.form)
                    RoomPasswordRow(state: state)
                    if let historyFieldID = state.historyFieldID {
                        RoomHistoryRow(form: $state.form, fieldID: historyFieldID)
                    }
                }
            }

            if state.form.containsAny(of: [.whois, .allowpm, .changesubject, .allowinvites, .moderatedroom]) {
                Section("In the room") {
                    RoomOptionRow(form: $state.form, option: .whois)
                    RoomOptionRow(form: $state.form, option: .allowpm)
                    RoomOptionRow(form: $state.form, option: .changesubject)
                    RoomOptionRow(form: $state.form, option: .allowinvites)
                    RoomOptionRow(form: $state.form, option: .moderatedroom)
                }
            }

            let moreOptionsFieldIDs = state.moreOptionsFieldIDs
            if !moreOptionsFieldIDs.isEmpty {
                Section(isExpanded: $isMoreOptionsExpanded) {
                    ForEach(moreOptionsFieldIDs, id: \.self) { fieldID in
                        DataFormFieldRow(form: $state.form, fieldID: fieldID)
                    }
                } header: {
                    DisclosureLabel("More Options", isExpanded: $isMoreOptionsExpanded)
                        .sectionHeading()
                        .accessibilityIdentifier("room-settings-more-options")
                }
            }
        }
        .formStyle(.grouped)
    }
}
