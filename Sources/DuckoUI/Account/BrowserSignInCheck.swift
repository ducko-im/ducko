import DuckoCore
import SwiftUI

/// Checks whether the server of an address offers sign-in through the browser, and sets `confirmedAddress` to the
/// address when it does.
///
/// The check sends the address to the server its domain names, and a half-typed domain can name someone else's server.
/// So the host passes an address only once the user has finished typing it, such as when the field loses focus.
///
/// The check never clears `confirmedAddress`. A check that finds no offer, fails or times out leaves an offer that a
/// failed sign-in confirmed, and the host clears it when the address changes.
///
/// A change of address, or the view going away, cancels the running check, so a result lands only for the address it
/// was made for.
private struct BrowserSignInCheck: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    let address: String?
    @Binding var confirmedAddress: String?

    func body(content: Content) -> some View {
        content
            .task(id: address) {
                guard let address, JIDValidation.isValidUserOrRoomJID(address) else { return }
                let isOffered = await environment.accountService.checkBrowserSignInOffered(address: address)
                guard isOffered, !Task.isCancelled else { return }
                confirmedAddress = address
            }
    }
}

extension View {
    /// Checks `address`, or nothing while it is nil.
    func browserSignInCheck(address: String?, confirmedAddress: Binding<String?>) -> some View {
        modifier(BrowserSignInCheck(address: address, confirmedAddress: confirmedAddress))
    }
}
