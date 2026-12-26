import DuckoCore
import SwiftUI

/// The emoji to react to a message with, and a button for the macOS emoji panel, which has the others.
struct ReactionPicker: View {
    let offer: ReactionOffer
    let reactions: [TranscriptRow.Reaction]
    let encryption: ReactionEncryptionCheck
    /// Both are told whether the picker said that reactions go out in the clear when it was drawn for the click.
    let pick: (_ emoji: String, _ acceptsUnencrypted: Bool) -> Void
    let openPanel: (_ acceptsUnencrypted: Bool) -> Void

    var body: some View {
        let saysUnencrypted = offer.saysUnencrypted(encryption)
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(offer.emojis, id: \.self) { emoji in
                    let isOwn = isOwn(emoji)
                    Button {
                        pick(emoji, saysUnencrypted)
                    } label: {
                        Text(verbatim: emoji)
                            .font(.system(size: 20))
                            // An emoji takes on the transparency of its text's color.
                            .foregroundStyle(.black)
                            .modifier(ReactionPickerButton(isOwn: isOwn))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOwn ? .isSelected : [])
                    .accessibilityIdentifier("reaction-pick-\(emoji)")
                }
                if offer.takesOthers {
                    Rectangle()
                        .fill(Palette.reactionBorder(isOwn: false))
                        .frame(width: 1, height: 20)
                        .padding(.horizontal, 3)
                    Button {
                        openPanel(saysUnencrypted)
                    } label: {
                        ReactSymbol()
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .modifier(ReactionPickerButton(isOwn: false))
                    }
                    .buttonStyle(.plain)
                    .tooltip("More Emoji")
                    .accessibilityLabel("More Emoji")
                    .accessibilityIdentifier("reaction-more-emoji")
                }
            }
            if offer.hasEncryptionLine {
                encryptionLine(saysUnencrypted: saysUnencrypted)
            }
        }
        .padding(6)
    }

    /// Takes the room of the notice whatever it says, so an answer that comes late moves nothing.
    private func encryptionLine(saysUnencrypted: Bool) -> some View {
        let notice = HStack(spacing: 5) {
            Image(systemName: "lock.open")
                .accessibilityHidden(true)
            Text(ReactionChip.unencryptedNotice)
        }
        return notice
            .hidden()
            .overlay {
                if saysUnencrypted {
                    notice
                } else if encryption.isRunning {
                    Text("Checking encryption…")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize()
            .padding(EdgeInsets(top: 5, leading: 4, bottom: 2, trailing: 4))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("reaction-encryption-line")
    }

    private func isOwn(_ emoji: String) -> Bool {
        reactions.contains { $0.isOwn && $0.id == ReactionEmoji.key(of: emoji) }
    }
}

/// The face of a button in the picker, with the fill and border of an own reaction's chip when the user has it there.
private struct ReactionPickerButton: ViewModifier {
    let isOwn: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .frame(width: 32, height: 32)
            .background {
                if isOwn {
                    RoundedRectangle(cornerRadius: 8).fill(Palette.reactionFill(isOwn: true))
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.reactionBorder(isOwn: true), lineWidth: 1)
                }
                RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(isHovering ? 0.1 : 0))
            }
            .contentShape(.rect(cornerRadius: 8))
            .onHover { isHovering = $0 }
    }
}
