import DuckoCore
import SwiftUI

/// The buttons at a message while the pointer is on it. Beside a bubble, React stands nearest to it.
struct MessageHoverBar: View {
    let message: ChatMessage
    let windowState: ChatWindowState
    let content: MessageBarContent
    /// On an image, the bar has a dark background of its own.
    let isOnTile: Bool
    /// Whether the emoji to react with are open, which marks React.
    let isPickerOpen: Bool
    let pickReaction: () -> Void

    nonisolated static let buttonSize: CGFloat = 24
    /// The space between the bar and the bubble, or the problem mark beside the bubble.
    nonisolated static let gap: CGFloat = 6

    static let widestWidth = width(buttonCount: MessageBarContent.buttonActions.count)

    static func width(of content: MessageBarContent) -> CGFloat {
        width(buttonCount: content.buttons.count)
    }

    /// The buttons and "…".
    private static func width(buttonCount: Int) -> CGFloat {
        CGFloat(buttonCount + 1) * buttonSize
    }

    /// Where the button is that opens the reaction picker: React, or "…" where that holds it.
    var frameOfPickerButton: CGRect {
        let index = content.buttons.firstIndex(of: .react) ?? content.buttons.count
        let position = isMirrored ? content.buttons.count - index : index
        return CGRect(x: CGFloat(position) * Self.buttonSize, y: 0, width: Self.buttonSize, height: Self.buttonSize)
    }

    /// Whether the buttons run from right to left, so that React stands nearest to the bubble.
    private var isMirrored: Bool {
        !isOnTile && message.isOutgoing
    }

    var body: some View {
        HStack(spacing: 0) {
            if isMirrored {
                moreButton
            }
            ForEach(isMirrored ? content.buttons.reversed() : content.buttons, id: \.self) { action in
                button(for: action)
            }
            if !isMirrored {
                moreButton
            }
        }
        .background(isOnTile ? Palette.imageShade : .clear, in: .capsule)
    }

    @ContentBuilder
    private func button(for action: MessageAction) -> some View {
        switch action {
        case .react:
            Button(action: pickReaction) {
                ReactSymbol()
                    .modifier(MessageHoverBarSymbol(isOnTile: isOnTile, isOn: isPickerOpen))
            }
            .buttonStyle(.plain)
            .tooltip("React")
            .accessibilityLabel("React")
            .accessibilityIdentifier("message-hover-react")
        case .reply:
            Button {
                windowState.startReply(to: message)
            } label: {
                Image(systemName: "arrowshape.turn.up.left")
                    .modifier(MessageHoverBarSymbol(isOnTile: isOnTile))
            }
            .buttonStyle(.plain)
            .tooltip("Reply")
            .accessibilityLabel("Reply")
            .accessibilityIdentifier("message-hover-reply")
        case .copy, .revealInFinder, .saveToDownloads, .edit, .retract, .moderate:
            EmptyView()
        }
    }

    private var moreButton: some View {
        Menu {
            MessageContextMenu(message: message, windowState: windowState, bar: content, pickReaction: pickReaction)
        } label: {
            Image(systemName: "ellipsis")
                .modifier(MessageHoverBarSymbol(isOnTile: isOnTile))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .tooltip("More")
        .accessibilityLabel("More")
        .accessibilityIdentifier("message-hover-more")
    }
}

/// A button's symbol in the bar, with a round highlight under the pointer and while what it opened is open.
private struct MessageHoverBarSymbol: ViewModifier {
    let isOnTile: Bool
    var isOn = false
    @State private var isHovering = false

    private var isHighlighted: Bool {
        isHovering || isOn
    }

    private var color: AnyShapeStyle {
        if isOnTile { return AnyShapeStyle(.white) }
        return isHighlighted ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
    }

    private var highlight: Color {
        isOnTile ? .white.opacity(0.25) : .primary.opacity(0.1)
    }

    func body(content: Content) -> some View {
        content
            .font(.body)
            .foregroundStyle(color)
            .frame(width: MessageHoverBar.buttonSize, height: MessageHoverBar.buttonSize)
            .background(isHighlighted ? highlight : .clear, in: .circle)
            // A plain button takes clicks only where its label draws, which is the symbol alone.
            .contentShape(.rect)
            .onHover { isHovering = $0 }
    }
}
