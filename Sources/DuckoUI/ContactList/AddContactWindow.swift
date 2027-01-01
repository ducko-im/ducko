import SwiftUI

/// The Add Contact window. A `ContactPrefill` replaces its form with one that is filled in, until the window closes.
public struct AddContactWindow: View {
    @Environment(WindowPrefills.self) private var prefills

    public init() {}

    public var body: some View {
        AddContactForm(prefill: prefills.contact)
            .id(prefills.contact?.id)
            .containerAccessibilityIdentifier("add-contact-window")
            // Outside the form's identity, so a form replaced by a newer prefill doesn't clear that one.
            .onDisappear { prefills.contact = nil }
    }
}
