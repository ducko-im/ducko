import DuckoCore
import SwiftUI

/// How many messages of the room's history a new arrival sees. A server that lists the choices gets a pop-up of
/// them; one that takes a number gets a number field.
struct RoomHistoryRow: View {
    private static let identifier = "room-settings-history"

    @Binding var form: DataFormInfo
    let fieldID: RoomConfigField.FieldID

    var body: some View {
        if let field = form.fields.first(where: { $0.id == fieldID }) {
            let label = field.option?.label ?? field.displayLabel
            if field.type == "list-single" {
                DataFormFieldRow(form: $form, fieldID: fieldID, label: label, optionLabel: Self.messagesLabel, identifier: Self.identifier)
            } else {
                LabeledContent(label) {
                    HStack {
                        TextField(label, text: $form.singleValue(for: fieldID))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                        Text("messages")
                    }
                }
                .accessibilityIdentifier(Self.identifier)
            }
        }
    }

    /// "N messages" for an option that is a count, or nil for the server's own label.
    private static func messagesLabel(_ value: String) -> String? {
        Int(value).map { $0 == 1 ? "1 message" : "\($0) messages" }
    }
}
