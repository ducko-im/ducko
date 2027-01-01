import DuckoCore
import Foundation

/// One opening of the New Chat sheet: the address it starts with, and the text for the chat's message field.
struct NewChatRequest: Identifiable {
    let id = UUID()
    var address = ""
    var draft: RedactedText?
}
