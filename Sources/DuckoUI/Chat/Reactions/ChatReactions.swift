import DuckoCore
import Foundation

/// What a chat window keeps for the user's reactions to the chat's messages.
@MainActor @Observable
final class ChatReactions {
    /// The emoji the user reacts with most, the same for every chat.
    let suggestions: ReactionSuggestions
    let encryption = ReactionEncryptionCheck()
    /// The message whose reaction is to come from the macOS emoji panel.
    var panelRequest: EmojiPanelRequest?
    /// The message whose reactions are all listed.
    private(set) var listedMessageID: UUID?
    /// The messages whose reactions the user changed since the chat was opened. Any of them can change again when the
    /// server refuses the reaction.
    @ObservationIgnored var changedMessages: Set<UUID> = []

    init(suggestions: ReactionSuggestions) {
        self.suggestions = suggestions
    }

    /// Whether all reactions on the message `id` are listed, as "+N" opens them.
    subscript(listsAllOn id: UUID) -> Bool {
        get { listedMessageID == id }
        set {
            if newValue {
                listedMessageID = id
            } else if listedMessageID == id {
                listedMessageID = nil
            }
        }
    }
}

/// One opening of the macOS emoji panel for a message.
struct EmojiPanelRequest: Identifiable {
    let id = UUID()
    let messageID: UUID
    /// Whether the picker said that the reaction goes out in the clear.
    let acceptsUnencrypted: Bool
}
