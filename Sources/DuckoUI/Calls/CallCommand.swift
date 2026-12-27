import DuckoCore
import SwiftUI

/// Call in the Contact menu. A view of its own, so that a call and its devices changing redraw this item alone and not
/// every scene of the app.
public struct CallCommand: View {
    let environment: AppEnvironment
    let target: ContactCommandTarget?
    let openChat: OpenChatAction

    public init(environment: AppEnvironment, target: ContactCommandTarget?, openChat: OpenChatAction) {
        self.environment = environment
        self.target = target
        self.openChat = openChat
    }

    private var chat: (jid: String, accountID: UUID)? {
        guard let key = target?.chatKey, let accountID = key.accountID,
              environment.callButtonState(jidString: key.jid, accountID: accountID) == .call else { return nil }
        return (key.jid, accountID)
    }

    public var body: some View {
        Button("Call") {
            if let chat { openChat.calling(chat.jid, accountID: chat.accountID) }
        }
        .accessibilityIdentifier("contact-menu-call")
        .disabled(chat == nil)
    }
}
