import DuckoCore
import Foundation

/// What the user can do with a message, in the order its menu lists it.
enum MessageAction: CaseIterable {
    case copy
    case reply
    case react
    case revealInFinder
    case saveToDownloads
    case edit
    case retract
    /// Removes someone else's message from a room.
    case moderate

    /// The actions that apply to `message`, all of which its right-click menu lists. `canReact` and `isModerator` say what
    /// the chat allows the user, and `sentFiles` holds the files the user uploaded that stand for their links.
    static func applying(
        to message: ChatMessage, sentFiles: [UUID: SentFile], canReact: Bool, isGroupchat: Bool, isModerator: Bool
    ) -> [Self] {
        allCases.filter { action in
            switch action {
            case .copy:
                !message.isRetracted && !message.isUndecryptable && message.call == nil
            case .reply:
                message.isReplyable
            case .react:
                canReact
            case .revealInFinder:
                message.hasLocalFile(among: sentFiles)
            case .saveToDownloads:
                !message.downloadableAttachments(besides: sentFiles).isEmpty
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
}
