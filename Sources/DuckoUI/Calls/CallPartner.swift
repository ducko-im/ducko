import DuckoCore
import Foundation

/// The person at the other end of a call, as every surface of the call names them.
public struct CallPartner: Equatable, Sendable {
    let name: String
    let address: String
    let avatarData: Data?
}

extension AppEnvironment {
    /// Named like their chat, or like their contact while there is no chat yet.
    func callPartner(of call: Call) -> CallPartner {
        let address = call.peerJIDString
        let contact = rosterService.knownContact(jidString: address, accountID: call.accountID)
        let chat = chatService.openConversations.first {
            $0.isDirectChat && $0.accountID == call.accountID && $0.jid.description == address
        }
        return CallPartner(name: chat?.title(with: contact) ?? contact?.displayName ?? address, address: address, avatarData: contact?.avatarData)
    }
}
