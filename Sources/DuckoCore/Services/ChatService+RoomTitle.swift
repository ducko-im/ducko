import DuckoXMPP
import Foundation

public extension ChatService {
    /// The name a room goes by, also when it has no conversation here.
    func roomTitle(forRoomJIDString jidString: String, accountID: UUID) -> String {
        guard let jid = BareJID.parse(jidString) else { return jidString }
        return openConversations.room(with: jid, accountID: accountID)?.displayTitle ?? jid.localPart ?? jid.description
    }
}
