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
    /// How far into the chip the leading slot reaches. The close button covers it.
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
    /// Whether the chip can show its close button and react to the pointer over it, which it does not while a tab is dragged.
    let allowsHover: Bool
    /// Whether the window is used by touch, which has no pointer to bring up the selected tab's close button.
    let isTouched: Bool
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
        return ContactPresenceDisplay.resolve(for: contact, presenceService: environment.presenceService)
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
        Button(action: onSelect) {
            HStack(spacing: Self.slotSpacing) {
                // The close button and the resting content replace each other at once. Without `.identity`, the glide of
                // a released tab would fade one into the other. The stack keeps the slot's room while it is empty.
                ZStack {
                    if !showsCloseButton {
                        activity
                            .transition(.identity)
                    }
                }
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
        }
        .buttonStyle(ChatTabChipStyle(isSelected: isSelected, isHovered: showsHover, isLifted: isLifted))
        .overlay(alignment: .leading) {
            if showsCloseButton {
                closeButton
            }
        }
        .onHover { isHovered = $0 }
        .tooltip(title)
        // Combining the children would add their buttons as further actions, so the chip names its actions itself.
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(title)
        .accessibilityValue(activity.accessibilityDescription)
        .accessibilityAction { onSelect() }
        .accessibilityAction(named: "Close Tab") { onClose() }
        .accessibilityActions { moveButtons }
        .accessibilityIdentifier("chat-tab-\(accessibilityKey)")
        // Outside the accessibility element, which would keep assistive tech from opening the menu.
        .contextMenu {
            Button("Close Tab", action: onClose)
            if moveLeft != nil || moveRight != nil {
                Divider()
            }
            moveButtons
        }
    }

    private var showsHover: Bool {
        isHovered && allowsHover
    }

    private var showsCloseButton: Bool {
        showsHover || isTouched && isSelected && allowsHover
    }

    @ContentBuilder
    private var moveButtons: some View {
        if let moveLeft {
            Button("Move Tab Left", action: moveLeft)
        }
        if let moveRight {
            Button("Move Tab Right", action: moveRight)
        }
    }

    private var closeButton: some View {
        Button {
            onClose()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .frame(width: Self.leadingSlotSize, height: Self.leadingSlotSize)
        .padding(.leading, Self.leadingPadding)
        .transition(.identity)
    }
}

private struct ChatTabChipStyle: ButtonStyle {
    let isSelected: Bool
    let isHovered: Bool
    let isLifted: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .background {
                if isLifted {
                    shape
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: .black.opacity(0.3), radius: 2.5, y: 1)
                }
                shape.fill(isSelected ? Color.accentColor.opacity(0.15) : .clear)
                shape.fill(.primary.opacity(shade(isPressed: configuration.isPressed)))
            }
            .contentShape(Rectangle())
    }

    /// How strongly the chip is shaded over its selection color. A selected chip already stands out, so only a press
    /// shades it.
    private func shade(isPressed: Bool) -> Double {
        if isPressed, !isLifted { return 0.12 }
        if isSelected { return 0 }
        return isHovered || isLifted ? 0.06 : 0
    }
}
