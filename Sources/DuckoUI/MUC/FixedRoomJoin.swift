import Foundation

/// A join of one room on one account in the Join Room form, where only the nickname and password can change.
struct FixedRoomJoin: Identifiable {
    let roomJID: String
    let accountID: UUID
    /// The nickname to fill in. A retry takes the one the room refused, else the stored one of the chat's room. A room
    /// that replaces the chat's room takes that stored one too.
    let nickname: String?

    var id: String {
        "\(accountID)/\(roomJID)"
    }
}
