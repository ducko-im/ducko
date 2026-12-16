import DuckoCore
import SwiftUI

/// The room's password. Editing it also turns the server's password requirement on or off to match. A password the
/// server did not send back leaves the field empty, with nothing in it to delete, so Remove Password beside it takes the
/// password away.
struct RoomPasswordRow: View {
    let state: RoomSettingsWindowState

    var body: some View {
        if state.form.field(.roomsecret) != nil {
            // The field keeps its place whether or not the button shows, so typing never moves the focus out of it.
            LabeledContent(RoomConfigOption.roomsecret.label) {
                HStack {
                    SecureField(
                        RoomConfigOption.roomsecret.label,
                        text: Binding(get: { state.password }, set: { state.setPassword($0) }),
                        prompt: Text(state.form.isRoomSecretWithheld ? "Unchanged" : "None")
                    )
                    .labelsHidden()
                    .accessibilityIdentifier("room-settings-password")

                    if state.form.canRemoveRoomSecret {
                        Button("Remove Password") {
                            state.removePassword()
                        }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("room-settings-remove-password")
                    }
                }
            }
        }
    }
}
