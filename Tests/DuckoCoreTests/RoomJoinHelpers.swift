import DuckoXMPP
import Foundation
@testable import DuckoCore

extension ChatService {
    /// Takes in the room's confirmation of the account's join of `room`, as the room's own presence for the account
    /// does, so the room takes the account's messages.
    func confirmJoin(of room: BareJID, accountID: UUID, as nickname: String = "me") async {
        await handleEvent(.roomJoined(room: room, occupancy: RoomOccupancy(nickname: nickname, occupants: [], subject: nil), isNewlyCreated: false), accountID: accountID)
    }
}
