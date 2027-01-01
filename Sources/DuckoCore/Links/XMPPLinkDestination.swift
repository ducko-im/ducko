import Foundation

/// What opening an `xmpp:` link shows the user. Without an `accountID`, several accounts are enabled and none fits, so
/// the user picks one.
public enum XMPPLinkDestination: Sendable, Hashable {
    case chat(address: String, accountID: UUID, draft: RedactedText?)
    case newChat(address: String, draft: RedactedText?)
    case addContact(address: String, name: String?, group: String?, accountID: UUID?)
    /// `draft` is for the room's chat once the user has joined.
    case joinRoom(address: String, nickname: String?, password: RedactedText?, accountID: UUID?, draft: RedactedText?)
}
