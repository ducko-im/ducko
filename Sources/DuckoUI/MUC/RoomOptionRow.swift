import DuckoCore
import SwiftUI

/// A standard room configuration field under its plain label and option names. It shows nothing when the server's form
/// leaves the field out.
struct RoomOptionRow: View {
    @Binding var form: DataFormInfo
    let option: RoomConfigOption

    var body: some View {
        if let field = form.field(option) {
            DataFormFieldRow(form: $form, fieldID: field.id, label: option.label, optionLabel: option.optionLabel(for:))
        }
    }
}

extension DataFormInfo {
    /// Whether the form holds an editable field for any of `options`, so a section with none of them is left out rather
    /// than shown empty.
    func containsAny(of options: Set<RoomConfigOption>) -> Bool {
        options.contains { field($0) != nil }
    }
}
