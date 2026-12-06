import DuckoCore
import Foundation

/// The optional caption line a `RoomRow` shows beneath the room's title. One
/// source of truth for the per-branch precedence so the row view (which renders
/// the text) and the contact-list height memo (which only needs `hasSecondLine`)
/// derive it identically — keeping the measured row height in lockstep with what
/// actually renders.
enum RoomCaption: Equatable {
    case subject(String)
    case participants(Int)
    /// The user is not in the room, or still joining it, while its account is connected.
    case membership(RoomMembership)
    case none

    var hasSecondLine: Bool {
        self != .none
    }

    /// Convenience reading the live participant count and membership, matching
    /// what `RoomRow` renders against (zero and none when the room has no bound
    /// account).
    @MainActor
    static func resolve(for conversation: Conversation, isCompact: Bool, chatService: ChatService) -> RoomCaption {
        resolve(
            roomSubject: conversation.roomSubject,
            participantCount: participantCount(for: conversation, chatService: chatService),
            membership: membership(of: conversation, chatService: chatService),
            isCompact: isCompact
        )
    }

    /// The one derivation of a room's occupant count, shared by the row and the contact-list height memo so they cannot
    /// disagree about the caption.
    @MainActor
    static func participantCount(for conversation: Conversation, chatService: ChatService) -> Int {
        conversation.accountID.map {
            chatService.participantCount(forRoomJIDString: conversation.jid.description, accountID: $0)
        } ?? 0
    }

    /// The room's membership while its account is connected, else nil.
    @MainActor
    static func membership(of conversation: Conversation, chatService: ChatService) -> RoomMembership? {
        conversation.accountID.flatMap {
            chatService.roomMembership(forRoomJIDString: conversation.jid.description, accountID: $0)
        }
    }

    static func resolve(roomSubject: String?, participantCount: Int, membership: RoomMembership?, isCompact: Bool) -> RoomCaption {
        guard !isCompact else { return .none }
        if let membership, membership != .joined {
            return .membership(membership)
        }
        if let subject = roomSubject, !subject.isEmpty {
            return .subject(subject)
        }
        if participantCount > 0 {
            return .participants(participantCount)
        }
        return .none
    }
}
