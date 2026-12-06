import Foundation

/// A join of one room on one account to try again in the Join Room dialog, where only the nickname and password can
/// change.
struct RoomJoinRetry: Identifiable {
    let roomJID: String
    let accountID: UUID
    /// The nickname to fill in: the one the room refused, else the stored one.
    let nickname: String?

    var id: String {
        "\(accountID)/\(roomJID)"
    }
}
