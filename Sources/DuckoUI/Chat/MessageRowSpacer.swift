import SwiftUI

/// The free side of a message's row in the chat. Beside the widest bubble it still has room for the widest bar, which then
/// ends where the other side's messages do.
struct MessageRowSpacer: View {
    var body: some View {
        Spacer(minLength: MessageHoverBar.gap + MessageHoverBar.widestWidth)
    }
}
