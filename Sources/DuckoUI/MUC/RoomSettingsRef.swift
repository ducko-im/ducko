import Foundation

/// Presentation value for a room's Settings window, one window per room and account. Carries the account because the
/// same room can be joined from two accounts, each with its own affiliation there. `roomJID` is the room's canonical bare
/// JID, so every opening path reaches the same window.
public struct RoomSettingsRef: Codable, Hashable {
    public var accountID: UUID
    public var roomJID: String

    public init(accountID: UUID, roomJID: String) {
        self.accountID = accountID
        self.roomJID = roomJID
    }
}
