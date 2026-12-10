import DuckoCore
import SwiftUI

/// The quiet marks after a conversation's name: a no-entry sign while the contact is blocked, a slashed bell while the
/// chat is muted. The surface gives them its name's font and weight and aligns them on the name's first baseline. They
/// draw at a small image scale, so they sit centered on the name's line. They are hidden from accessibility, so the
/// surface puts `accessibilityValue(after:then:)` in its own value.
struct ConversationMarks: View {
    /// The width one mark adds beside a name, for the contact list, which sizes itself to its names.
    static let markWidth: CGFloat = 16

    let isBlocked: Bool
    let isMuted: Bool

    var accessibilityParts: [String] {
        (isBlocked ? ["Blocked"] : []) + (isMuted ? ["Muted"] : [])
    }

    /// A surface's accessibility value with the marks in it: `lead`, the marks, then `trail`, joined by commas, with
    /// empty parts left out.
    func accessibilityValue(after lead: String? = nil, then trail: String = "") -> String {
        ([lead].compactMap(\.self) + accessibilityParts + [trail]).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var width: CGFloat {
        CGFloat(accessibilityParts.count) * Self.markWidth
    }

    var body: some View {
        HStack(spacing: 2) {
            if isBlocked {
                Image(systemName: "nosign")
            }
            if isMuted {
                Image(systemName: "bell.slash")
            }
        }
        .imageScale(.small)
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

extension ConversationMarks {
    /// A roster contact's marks: blocked as the roster has them, muted as their direct chat on the account is.
    @MainActor
    init(contact: Contact, chatService: ChatService) {
        self.init(isBlocked: contact.isBlocked, isMuted: chatService.isMuted(jidString: contact.jid.description, accountID: contact.accountID))
    }

    /// The marks of a conversation without a roster contact behind it, such as a room: muted as it is, never blocked.
    init(conversation: Conversation) {
        self.init(isBlocked: false, isMuted: conversation.isMuted)
    }
}
