import DuckoCore
import SwiftUI

extension View {
    /// Asks before blocking `contact`, named in the title, in the words every Block… uses. The dialog keeps `contact`
    /// while it shows and hands it to `onBlock`, since dismissing the dialog can clear its source before the button's
    /// action runs.
    func blockConfirmation(
        isPresented: Binding<Bool>,
        presenting contact: Contact?,
        confirmIdentifier: String,
        onBlock: @escaping (Contact) -> Void
    ) -> some View {
        confirmationDialog(
            "Block \(contact?.displayName ?? "")?", isPresented: isPresented, titleVisibility: .visible, presenting: contact
        ) { contact in
            Button("Block") { onBlock(contact) }
                .accessibilityIdentifier(confirmIdentifier)
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("They won’t be able to message you or see your status.")
        }
    }
}
