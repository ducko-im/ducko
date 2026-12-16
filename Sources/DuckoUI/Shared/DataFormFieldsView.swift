import DuckoCore
import SwiftUI

/// An XMPP data form as one form section: its title as the header, then its instructions and the fields a user sees,
/// each between the views `above` and `below` give it.
struct DataFormFieldsView<Above: View, Below: View>: View {
    @Binding var form: DataFormInfo
    private let above: (RoomConfigField) -> Above
    private let below: (RoomConfigField) -> Below

    private var displayedFields: [RoomConfigField] {
        form.fields.filter(\.isDisplayed)
    }

    init(form: Binding<DataFormInfo>, @ContentBuilder above: @escaping (RoomConfigField) -> Above, @ContentBuilder below: @escaping (RoomConfigField) -> Below) {
        self._form = form
        self.above = above
        self.below = below
    }

    var body: some View {
        Section {
            ForEach(Array(form.instructions.enumerated()), id: \.offset) { _, instruction in
                Text(instruction)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(displayedFields) { field in
                above(field)
                DataFormFieldRow(form: $form, fieldID: field.id)
                below(field)
            }
        } header: {
            if let title = form.title {
                Text(title)
            }
        }
    }
}
