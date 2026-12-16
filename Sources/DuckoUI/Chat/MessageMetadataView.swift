import DuckoCore
import SwiftUI

/// A message's "Edited" label, time, encryption mark and delivery mark, drawn in its bubble's bottom trailing corner or
/// on a strip over an image.
struct MessageMetadataView: View {
    enum Style: Equatable {
        case bubble(isOutgoing: Bool)
        /// On the dark strip laid over an image: one drawn without a bubble, or a grid's last tile.
        case overImage
    }

    let message: ChatMessage
    let style: Style

    private static let font = Font.caption2
    private static let spacing: CGFloat = 4

    var body: some View {
        HStack(spacing: Self.spacing) {
            if message.isEdited, !message.isRetracted {
                Text(Self.editedLabel)
                    .italic()
                    .help(editedTooltip)
                    .accessibilityLabel(editedAccessibilityLabel)
            }

            Text(message.timestamp, style: .time)
                .monospacedDigit()

            if message.isUndecryptable {
                Image(systemName: Self.undecryptableSymbol)
                    .foregroundStyle(warningStyle)
                    .accessibilityIdentifier("undecryptable-indicator")
            } else if message.isFromUntrustedDevice {
                Image(systemName: Self.untrustedSymbol)
                    .foregroundStyle(warningStyle)
                    .help(untrustedDeviceLabel)
                    .accessibilityLabel(untrustedDeviceLabel)
                    .accessibilityIdentifier("untrusted-encrypted-indicator")
            } else if message.isEncrypted {
                Image(systemName: Self.encryptedSymbol)
                    .accessibilityIdentifier("encrypted-indicator")
            }

            if message.isOutgoing, message.isDelivered {
                deliveryMark
            }
        }
        .font(Self.font)
        .foregroundStyle(secondaryStyle)
    }

    /// One check once the message reached the contact, two once they read it.
    private var deliveryMark: some View {
        let label = message.isDisplayed ? "Read" : "Delivered"
        return HStack(spacing: -4) {
            Image(systemName: "checkmark")
            if message.isDisplayed {
                Image(systemName: "checkmark")
            }
        }
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier(message.isDisplayed ? "read-indicator" : "delivered-indicator")
    }

    private var secondaryStyle: AnyShapeStyle {
        switch style {
        case let .bubble(isOutgoing): Palette.bubbleSecondaryText(isOutgoing: isOutgoing)
        case .overImage: AnyShapeStyle(Color.white)
        }
    }

    /// Orange on an incoming bubble. On a sent bubble or over an image, orange would not stand out from the fill, so a
    /// warning takes the color of the time there.
    private var warningStyle: AnyShapeStyle {
        style == .bubble(isOutgoing: false) ? AnyShapeStyle(Color.orange) : secondaryStyle
    }

    // MARK: - Reserve

    /// The metadata as one run of text, as wide as the view draws it or wider, for a probe to append after a message's
    /// last line. Every piece is a visible glyph, since a trailing space would hang past the line's end and always fit.
    static func reserveText(for message: ChatMessage) -> Text {
        var pieces: [Text] = []
        if message.isEdited, !message.isRetracted {
            pieces.append(Text(editedLabel).italic())
        }
        pieces.append(Text(message.timestamp, style: .time).monospacedDigit())
        if let symbol = encryptionSymbol(of: message) {
            pieces.append(Text(Image(systemName: symbol)))
        }
        if message.isOutgoing, message.isDelivered {
            // The delivery mark draws its two checks overlapping, so they stay one piece without a separator.
            let check = Text(Image(systemName: "checkmark"))
            pieces.append(message.isDisplayed ? Text("\(check)\(check)") : check)
        }
        // An en space is wider than the stack's spacing at this size, and one also sets the reserve apart from the text.
        let separator = Text(verbatim: "\u{2002}")
        let joined = pieces.dropFirst().reduce(pieces[0]) { Text("\($0)\(separator)\($1)") }
        return Text("\(separator)\(joined.font(font))")
    }

    private static func encryptionSymbol(of message: ChatMessage) -> String? {
        if message.isUndecryptable { return undecryptableSymbol }
        if message.isFromUntrustedDevice { return untrustedSymbol }
        return message.isEncrypted ? encryptedSymbol : nil
    }

    private static let undecryptableSymbol = "lock.trianglebadge.exclamationmark.fill"
    private static let untrustedSymbol = "exclamationmark.shield"
    private static let encryptedSymbol = "lock.fill"

    // MARK: - Labels

    private static let editedLabel = "Edited"

    private var untrustedDeviceLabel: String {
        "Sent from a device you haven't trusted"
    }

    private var editedTooltip: String {
        message.editedAt?.formatted(date: .abbreviated, time: .standard) ?? ""
    }

    private var editedAccessibilityLabel: String {
        guard let editedAt = message.editedAt else { return Self.editedLabel }
        return "Edited \(editedAt.formatted(.relative(presentation: .named)))"
    }
}
