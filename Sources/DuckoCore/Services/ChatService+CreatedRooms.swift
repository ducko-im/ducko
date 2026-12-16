import Foundation

public extension ChatService {
    /// Whether the room under `accountID` was just created (locked, awaiting initial config).
    func isRoomNewlyCreated(jidString: String, accountID: UUID) -> Bool {
        roomService.isRoomNewlyCreated(jidString: jidString, accountID: accountID)
    }

    /// Every room this app created and has not configured yet, on every account.
    var newlyCreatedRooms: [(roomJID: String, accountID: UUID)] {
        roomService.newlyCreatedRooms
    }
}
