import DuckoCore
import SwiftUI

/// A message's "Edited" label, time, encryption mark and delivery icon, drawn in its bubble's bottom trailing corner or
/// on a strip over an image.
struct MessageMetadataView: View {
    enum Style: Equatable {
        case bubble(isOutgoing: Bool)
        /// On the dark strip laid over an image: one drawn without a bubble, or a grid's tile.
        case overImage
    }

    let message: ChatMessage
    let sendState: ChatMessage.SendState?
    let style: Style
    /// Whether the marks stand below the time rather than beside it.
    var stacksMarks = false

    /// Below the 10 points Apple advises as the least for text on macOS, so that it takes little of a message's line.
    private static let font = Font.system(size: 9, weight: .medium)
    private static let spacing: CGFloat = 4

    var body: some View {
        Group {
            if stacksMarks {
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(spacing: Self.spacing) { time }
                    HStack(spacing: Self.spacing) { marks }
                }
            } else {
                HStack(spacing: Self.spacing) {
                    time
                    marks
                }
            }
        }
        .font(Self.font)
        .foregroundStyle(secondaryStyle)
    }

    @ContentBuilder
    private var time: some View {
        if message.isEdited, !message.isRetracted {
            Text(Self.editedLabel)
                .italic()
                .help(editedTooltip)
                .accessibilityLabel(editedAccessibilityLabel)
        }

        Text(message.timestamp, style: .time)
            .monospacedDigit()
    }

    @ContentBuilder
    private var marks: some View {
        if message.isUndecryptable {
            Image(systemName: Self.undecryptableSymbol)
                .foregroundStyle(warningStyle)
                .accessibilityIdentifier("undecryptable-indicator")
        } else if message.isFromUntrustedDevice {
            Image(systemName: Self.untrustedSymbol)
                .foregroundStyle(warningStyle)
                .tooltip(untrustedDeviceLabel)
                .accessibilityLabel(untrustedDeviceLabel)
                .accessibilityIdentifier("untrusted-encrypted-indicator")
        } else if message.isEncrypted {
            Image(systemName: Self.encryptedSymbol)
                .accessibilityIdentifier("encrypted-indicator")
        }

        if message.isOutgoing {
            deliverySlot
        }
    }

    /// Keeps its room while there is no icon to show, so that one appearing moves nothing.
    @ContentBuilder
    private var deliverySlot: some View {
        if let icon = sendState.flatMap(DeliveryIcon.init) {
            Image(systemName: icon.symbol)
                .tooltip(icon.label)
                .accessibilityLabel(icon.label)
                .accessibilityIdentifier(icon.accessibilityIdentifier)
        } else {
            Image(systemName: DeliveryIcon.sentSymbol)
                .hidden()
                .accessibilityHidden(true)
        }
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
        if message.isOutgoing {
            pieces.append(Text(Image(systemName: DeliveryIcon.sentSymbol)))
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
        "Sent or changed from a device you haven't trusted"
    }

    private var editedTooltip: String {
        message.editedAt?.formatted(date: .abbreviated, time: .standard) ?? ""
    }

    private var editedAccessibilityLabel: String {
        guard let editedAt = message.editedAt else { return Self.editedLabel }
        return "Edited \(editedAt.formatted(.relative(presentation: .named)))"
    }
}
