import DuckoCore

/// What the user can do with a message, in the order its menu lists it.
enum MessageAction: CaseIterable {
    case copy
    case reply
    case react
    case revealInFinder
    case edit
    case retract
    /// Removes someone else's message from a room.
    case moderate

    /// The actions that apply to `message`, all of which its right-click menu lists. `canReact` and `isModerator` say what
    /// the chat allows the user.
    static func applying(to message: ChatMessage, canReact: Bool, isGroupchat: Bool, isModerator: Bool) -> [Self] {
        allCases.filter { action in
            switch action {
            case .copy:
                !message.isRetracted && !message.isUndecryptable && message.call == nil
            case .reply:
                canReply(to: message)
            case .react:
                canReact
            case .revealInFinder:
                message.attachments.contains { $0.localFileURL != nil }
            case .edit:
                message.isEditable
            case .retract:
                // A room message is retracted by the stanza-id the room assigns once it echoes the message.
                message.isOutgoing && !message.isRetracted && message.stanzaID != nil && (!isGroupchat || message.serverID != nil)
            case .moderate:
                !message.isOutgoing && !message.isRetracted && message.serverID != nil && isGroupchat && isModerator
            }
        }
    }

    /// A room message is replied to by the stanza-id the room assigns once it echoes the message.
    static func canReply(to message: ChatMessage) -> Bool {
        !message.isRetracted && !message.isUndecryptable && message.replyReference != nil
    }
}
