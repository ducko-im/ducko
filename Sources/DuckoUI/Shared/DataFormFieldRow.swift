import DuckoCore
import SwiftUI

/// One field of an XMPP data form as a control of its type, editing the field's values in place.
///
/// `label` replaces the server's label and its description. `optionLabel` names a list field's option by its value,
/// returning nil to keep the server's label for it. `identifier` replaces the row's `data-form-field-<var>` identifier.
struct DataFormFieldRow: View {
    @Binding var form: DataFormInfo
    let fieldID: RoomConfigField.FieldID
    var label: String?
    var optionLabel: ((String) -> String?)?
    var identifier: String?

    var body: some View {
        if let field = form.fields.first(where: { $0.id == fieldID }) {
            fieldRow(for: field)
                .accessibilityIdentifier(identifier ?? "data-form-field-\(field.variable ?? "")")
        }
    }

    @ViewBuilder
    private func fieldRow(for field: RoomConfigField) -> some View {
        switch field.type {
        case "fixed":
            Text(field.values.joined(separator: "\n"))
                .foregroundStyle(.secondary)
        case "boolean":
            Toggle(isOn: $form.boolValue(for: field.id)) {
                fieldLabel(for: field, marksRequired: true)
            }
        case "list-single":
            Picker(selection: $form.singleValue(for: field.id)) {
                ForEach(field.options, id: \.value) { option in
                    Text(displayName(of: option)).tag(option.value)
                }
            } label: {
                fieldLabel(for: field, marksRequired: true)
            }
        case "text-multi", "jid-multi":
            LabeledContent {
                TextEditor(text: $form.multiLineValue(for: field.id))
                    .frame(height: 60)
            } label: {
                fieldLabel(for: field, marksRequired: true)
            }
        case "list-multi":
            LabeledContent {
                VStack(alignment: .leading) {
                    ForEach(field.options, id: \.value) { option in
                        Toggle(displayName(of: option), isOn: $form.isOptionSelected(option.value, for: field.id))
                    }
                }
            } label: {
                fieldLabel(for: field, marksRequired: true)
            }
        case "text-private":
            SecureField(text: $form.singleValue(for: field.id), prompt: requiredPrompt(for: field)) {
                fieldLabel(for: field, marksRequired: false)
            }
        default:
            TextField(text: $form.singleValue(for: field.id), prompt: requiredPrompt(for: field)) {
                fieldLabel(for: field, marksRequired: false)
            }
        }
    }

    /// `label` or the field's own label. Without `label`, the field's description shows as a subtitle, and for controls
    /// without a placeholder a required marker does too.
    @ViewBuilder
    private func fieldLabel(for field: RoomConfigField, marksRequired: Bool) -> some View {
        Text(label ?? field.displayLabel)
        if label == nil, let description = field.description {
            Text(description)
        }
        if marksRequired, field.isRequired {
            Text("Required")
        }
    }

    /// Text fields mark a required field with a "Required" placeholder, as macOS forms do.
    private func requiredPrompt(for field: RoomConfigField) -> Text? {
        field.isRequired ? Text("Required") : nil
    }

    private func displayName(of option: (label: String?, value: String)) -> String {
        optionLabel?(option.value) ?? option.label ?? option.value
    }
}

// MARK: - Field Bindings

extension Binding where Value == DataFormInfo {
    /// A boolean field's value, where "1" or "true" is on and anything else, no value included, is off.
    func boolValue(for id: RoomConfigField.FieldID) -> Binding<Bool> {
        Binding<Bool>(
            get: { wrappedValue.fields.first(where: { $0.id == id })?.isOn ?? false },
            set: { isOn in setValue(isOn ? "1" : "0", for: id) }
        )
    }

    /// A field's first value, or the empty string when it has none.
    func singleValue(for id: RoomConfigField.FieldID) -> Binding<String> {
        Binding<String>(
            get: { wrappedValue.fields.first(where: { $0.id == id })?.values.first ?? "" },
            set: { newValue in setValue(newValue, for: id) }
        )
    }

    func isOptionSelected(_ value: String, for id: RoomConfigField.FieldID) -> Binding<Bool> {
        Binding<Bool>(
            get: { wrappedValue.fields.first(where: { $0.id == id })?.values.contains(value) ?? false },
            set: { isSelected in
                guard let index = wrappedValue.fields.firstIndex(where: { $0.id == id }) else { return }
                wrappedValue.fields[index].setOption(value, isSelected: isSelected)
            }
        )
    }

    func multiLineValue(for id: RoomConfigField.FieldID) -> Binding<String> {
        Binding<String>(
            get: { wrappedValue.fields.first(where: { $0.id == id })?.values.joined(separator: "\n") ?? "" },
            set: { newValue in
                if let index = wrappedValue.fields.firstIndex(where: { $0.id == id }) {
                    wrappedValue.fields[index].values = newValue.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                }
            }
        )
    }

    /// Replaces a field's values with the one value given.
    func setValue(_ value: String, for id: RoomConfigField.FieldID) {
        if let index = wrappedValue.fields.firstIndex(where: { $0.id == id }) {
            wrappedValue.fields[index].values = [value]
        }
    }
}
