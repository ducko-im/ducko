import Foundation

/// Presentation value for a room's Invite window, one window per room and account. Carries the account because the
/// same room can be joined from two accounts, and the invitation goes out from the account that is in it.
public struct RoomInviteRef: Codable, Hashable {
    public var accountID: UUID
    public var roomJID: String

    public init(accountID: UUID, roomJID: String) {
        self.accountID = accountID
        self.roomJID = roomJID
    }
}
