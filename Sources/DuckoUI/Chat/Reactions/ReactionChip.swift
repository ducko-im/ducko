import DuckoCore
import SwiftUI

/// One emoji on a message, with how many people have it there. The user's own is told apart by its border and fill.
struct ReactionChip: View {
    let reaction: TranscriptRow.Reaction
    /// Adds or removes the user's own. Without it, the chip is not a button.
    let toggle: (() -> Void)?
    /// Whether what the toggle sends goes out in the clear although the chat or the message is encrypted.
    let goesUnencrypted: Bool
    let hasRing: Bool
    var minWidth: CGFloat = 0

    nonisolated static let height: CGFloat = 22
    static let unencryptedNotice = ChatService.unencryptedReactionNotice

    /// Said before the click, which sends the user's own at once.
    private var notice: String? {
        toggle != nil && goesUnencrypted ? Self.unencryptedNotice : nil
    }

    /// Nil for one that nobody has anymore, which the list of all reactions keeps.
    private var people: String? {
        reaction.people.isEmpty ? nil : reaction.people.formatted(.list(type: .and))
    }

    private var label: String {
        let count = reaction.people.count
        return ([reaction.emoji] + (count > 1 ? [count.formatted()] : []) + [people ?? "removed"]).joined(separator: ", ")
    }

    var body: some View {
        Group {
            if let toggle {
                Button(action: toggle) { face }
                    .buttonStyle(.plain)
            } else {
                face
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .help([people, notice].compactMap(\.self).joined(separator: "\n"))
        .accessibilityLabel(label)
        // `help` sets the hint too, which would read the people twice.
        .accessibilityHint(Text(verbatim: notice ?? ""))
        .accessibilityAddTraits(reaction.isOwn ? .isSelected : [])
        .accessibilityIdentifier("message-reaction-\(reaction.emoji)")
    }

    private var face: some View {
        HStack(spacing: 4) {
            Text(verbatim: reaction.emoji)
                .font(.body)
                // An emoji takes on the transparency of its text's color.
                .foregroundStyle(.black)
            if reaction.people.count > 1 {
                Text(reaction.people.count, format: .number)
            }
        }
        .modifier(ReactionChipChrome(isOwn: reaction.isOwn, hasRing: hasRing, isButton: toggle != nil, minWidth: minWidth))
    }
}

/// The capsule of a chip, and of the "+N" after the chips.
struct ReactionChipChrome: ViewModifier {
    let isOwn: Bool
    /// Whether a ring in the window's background color sets the chip apart from the bubble under it.
    let hasRing: Bool
    let isButton: Bool
    var minWidth: CGFloat = 0
    @State private var isHovering = false

    private static let ringWidth: CGFloat = 2

    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(Palette.reactionText(isOwn: isOwn))
            .padding(.horizontal, 7)
            .frame(minWidth: minWidth, minHeight: ReactionChip.height, maxHeight: ReactionChip.height)
            .fixedSize()
            .background {
                Capsule().fill(Palette.reactionFill(isOwn: isOwn))
                Capsule().fill(.primary.opacity(isButton && isHovering ? 0.07 : 0))
                Capsule().strokeBorder(Palette.reactionBorder(isOwn: isOwn), lineWidth: 1)
            }
            .background {
                if hasRing {
                    Capsule()
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .padding(-Self.ringWidth)
                }
            }
            .contentShape(.capsule)
            .onHover { isHovering = $0 }
    }
}
