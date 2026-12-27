import DuckoCore
import SwiftUI

struct ChatTabChip: View {
    private static let leadingSlotSize = ConversationActivitySlot.size
    private static let trailingPadding: CGFloat = 8
    /// The presence dot sits centered in a wider leading slot. Less leading padding puts it as far from the chip's
    /// leading edge as the label is from the trailing edge.
    private static let leadingPadding = trailingPadding - ConversationActivitySlot.dotOverhang
    /// With the dot centered in its slot, this puts the label as far from the dot as the dot is from the chip's edge.
    private static let slotSpacing = leadingPadding
    /// Fixed width around the label.
    static let chrome = leadingSlotSize + slotSpacing + leadingPadding + trailingPadding
    /// How far into the chip the leading slot reaches, which holds the close button.
    static let leadingSlotRange = leadingPadding ... leadingPadding + leadingSlotSize

    @Environment(AppEnvironment.self) private var environment
    let key: ConversationKey
    let state: ChatWindowState?
    let isSelected: Bool
    let width: CGFloat
    /// Tells the tab's account from others with the same address, shown after the name. Nil when the tab needs no label.
    let accountLabel: String?
    /// Whether another tab has the same address, under another account.
    let sharesAddress: Bool
    /// Whether the chip is being dragged above the others.
    let isLifted: Bool
    let canShowClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    /// Moves the tab one place left, or nil when it is first.
    let moveLeft: (() -> Void)?
    /// Moves the tab one place right, or nil when it is last.
    let moveRight: (() -> Void)?
    @State private var isHovered = false

    private enum TabKind {
        case room
        case privateMessage
        case direct
    }

    private var conversation: Conversation? {
        state?.conversation
    }

    private var kind: TabKind {
        if conversation?.type == .groupchat { return .room }
        if conversation?.occupantNickname != nil { return .privateMessage }
        return .direct
    }

    private var displayName: String {
        state?.displayName ?? key.jid
    }

    private var activity: ConversationActivitySlot {
        ConversationActivitySlot(
            unreadCount: state?.unreadCount ?? 0,
            isMuted: state?.liveConversation?.isMuted == true,
            isTyping: kind == .direct && environment.chatService.isPartnerTyping(jidString: key.jid, accountID: key.accountID),
            resting: resting,
            isOnCall: kind == .direct && key.accountID.flatMap { environment.callService.currentCall(with: key.jid, accountID: $0) } != nil
        )
    }

    private var resting: ConversationActivitySlot.Resting {
        switch kind {
        case .room:
            .symbol("number")
        case .privateMessage:
            .symbol("person.crop.circle")
        case .direct:
            .presence(presenceDisplay)
        }
    }

    private var presenceDisplay: ContactPresenceDisplay {
        guard let contact = state?.contact else {
            return .unknown
        }
        return ContactPresenceDisplay.resolve(for: contact, accountID: key.accountID, presenceService: environment.presenceService)
    }

    /// The name and account label as one text, since VoiceOver and the tooltip each take one for the whole chip.
    private var title: String {
        AccountIndicator.tabTitle(name: displayName, accountLabel: accountLabel)
    }

    /// JID-only when unique; account-qualified while the JID is open under more than one account so the
    /// same-JID tabs are individually addressable by automation. Single-account users keep the plain `{jid}` id.
    private var accessibilityKey: String {
        AccountIndicator.qualified(key.jid, accountID: key.accountID, qualify: sharesAddress, accountService: environment.accountService)
    }

    var body: some View {
        let activity = activity
        HStack(spacing: Self.slotSpacing) {
            leadingSlot(activity)
                .frame(width: Self.leadingSlotSize, height: Self.leadingSlotSize)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(displayName)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let accountLabel {
                    // Two tabs of one address usually share their name, so the label gets no lower layout priority than the name.
                    AccountLabelText(label: accountLabel)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, Self.leadingPadding)
        .padding(.trailing, Self.trailingPadding)
        .padding(.vertical, 5)
        .frame(width: width)
        .background { chipBackground }
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover { isHovered = $0 }
        .tooltip(title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(title)
        .accessibilityValue(activity.accessibilityDescription)
        .accessibilityAction { onSelect() }
        // The close button only appears on hover, so expose closing as a named action
        // for keyboard and VoiceOver users.
        .accessibilityAction(named: "Close Tab") { onClose() }
        .accessibilityActions {
            if let moveLeft {
                Button("Move Tab Left", action: moveLeft)
            }
            if let moveRight {
                Button("Move Tab Right", action: moveRight)
            }
        }
        .accessibilityIdentifier("chat-tab-\(accessibilityKey)")
    }

    private var fillColor: Color {
        if isSelected { return .accentColor.opacity(0.15) }
        return isLifted ? .primary.opacity(0.06) : .clear
    }

    private var chipBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return shape
            .fill(fillColor)
            .background {
                if isLifted {
                    shape
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: .black.opacity(0.3), radius: 2.5, y: 1)
                }
            }
    }

    /// The close button and the resting content replace each other at once. Without `.identity`, the glide of a released
    /// tab would fade one into the other.
    @ViewBuilder
    private func leadingSlot(_ activity: ConversationActivitySlot) -> some View {
        if isHovered, canShowClose {
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat-tab-close-\(accessibilityKey)")
            .transition(.identity)
        } else {
            activity
                .transition(.identity)
        }
    }
}
