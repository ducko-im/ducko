import DuckoCore
import SwiftUI

struct RoomRow: View {
    @Environment(AppEnvironment.self) private var environment
    let conversation: Conversation
    let isCompact: Bool

    private var participantCount: Int {
        RoomCaption.participantCount(for: conversation, chatService: environment.chatService)
    }

    /// One derivation feeds the ring, the caption and the accessibility value, so a row cannot say it is joined in one
    /// place and not another.
    private var membership: RoomMembership? {
        RoomCaption.membership(of: conversation, chatService: environment.chatService)
    }

    /// The state the row names while the user is not in the room on a connected account.
    private var stateText: String? {
        guard let membership, membership != .joined else { return nil }
        return membership.displayText
    }

    private var display: ContactPresenceDisplay {
        ContactPresenceDisplay.resolve(isJoined: membership == .joined)
    }

    private var activity: ConversationActivitySlot {
        ConversationActivitySlot(unreadCount: conversation.unreadCount, isMuted: conversation.isMuted, isTyping: false, resting: .presence(display))
    }

    /// The disambiguation label shown when another account lists this room too; nil otherwise.
    private var accountLabel: String? {
        AccountIndicator.roomLabel(for: conversation, chatService: environment.chatService, accountService: environment.accountService)
    }

    var body: some View {
        let activity = activity
        let membership = membership
        let marks = ConversationMarks(conversation: conversation)
        let caption = RoomCaption.resolve(
            roomSubject: conversation.roomSubject, participantCount: participantCount, membership: membership, isCompact: isCompact
        )
        HStack(spacing: 8) {
            // Laid out as wide as the dot, so the dot and name line up with the "me" header's bare dot.
            activity
                .padding(.horizontal, -ConversationActivitySlot.dotOverhang)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(conversation.displayTitle)
                        .fontWeight(.medium)
                        .singleLine()

                    if let accountLabel {
                        AccountLabelText(label: accountLabel)
                            .layoutPriority(-1)
                    }

                    marks.fontWeight(.medium)
                }

                switch caption {
                case let .subject(subject):
                    Text(joiningLines: subject)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .singleLine()
                case let .participants(count):
                    Text(count.counted("participant", "participants"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .singleLine()
                case let .membership(membership):
                    Text(membership.displayText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .singleLine()
                case .none:
                    EmptyView()
                }
            }

            Spacer()

            // Rooms have no avatar, so the icon takes the avatar's place and keeps both kinds of row aligned.
            if !isCompact {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: AvatarView.defaultSize * 0.45))
                    .foregroundStyle(.secondary)
                    .frame(width: AvatarView.defaultSize, height: AvatarView.defaultSize)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(marks.accessibilityValue(after: stateText, then: activity.accessibilityDescription))
        .accessibilityIdentifier("room-row-\(conversation.jid)")
    }
}
