import DuckoCore
import SwiftUI

/// The room's name, description and language, and whether it is listed and kept.
struct RoomGeneralTab: View {
    @Binding var form: DataFormInfo

    var body: some View {
        Form {
            if form.containsAny(of: [.roomname, .roomdesc, .lang]) {
                Section {
                    RoomOptionRow(form: $form, option: .roomname)
                    RoomOptionRow(form: $form, option: .roomdesc)
                    RoomLanguageRow(form: $form)
                }
            }

            if form.containsAny(of: [.publicroom, .persistentroom]) {
                Section {
                    RoomOptionRow(form: $form, option: .publicroom)
                    RoomOptionRow(form: $form, option: .persistentroom)
                }
            }
        }
        .formStyle(.grouped)
    }
}
