import DuckoCore
import SwiftUI
import Testing
@testable import DuckoUI
@testable import DuckoXMPP

@MainActor
struct DataFormFieldBindingTests {
    /// The editor sends every field back, those the user left alone included.
    @Test func `a multi-line field keeps its blank lines from the server's form through the editor to the submitted one`() {
        var field = DuckoXMPP.XMLElement(name: "field", attributes: ["var": "rules", "type": "text-multi"])
        for line in ["Be kind.", "", "No spam."] {
            var value = DuckoXMPP.XMLElement(name: "value")
            if !line.isEmpty { value.addText(line) }
            field.addChild(value)
        }
        var received = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.dataForms, attributes: ["type": "form"])
        received.addChild(field)
        var form = DataFormInfo(from: parseDataForm(received))

        let editor = Binding(get: { form }, set: { form = $0 }).multiLineValue(for: .variable("rules"))
        #expect(editor.wrappedValue == "Be kind.\n\nNo spam.")
        editor.wrappedValue += "\nHave fun."

        let submitted = buildSubmitForm(form.fields.map { $0.toDataFormField() }).children(named: "field")
        #expect(submitted.map { $0.children(named: "value").map { $0.textContent ?? "" } } == [["Be kind.", "", "No spam.", "Have fun."]])
    }
}
