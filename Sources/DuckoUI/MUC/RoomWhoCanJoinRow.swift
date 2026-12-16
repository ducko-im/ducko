import DuckoCore
import SwiftUI

/// The room's members-only switch as a choice between anyone and members only.
struct RoomWhoCanJoinRow: View {
    @Binding var form: DataFormInfo

    var body: some View {
        if let field = form.field(.membersonly) {
            Picker(RoomConfigOption.membersonly.label, selection: $form.boolValue(for: field.id)) {
                Text("Anyone").tag(false)
                Text("Members only").tag(true)
            }
            .accessibilityIdentifier("room-settings-who-can-join")
        }
    }
}
