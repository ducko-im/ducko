import AppKit
import SwiftUI

public enum Palette {
    static let accent = Color(light: 0x307ABD, dark: 0x3C7BB1)
    private static let outgoingBubble = accent
    private static let incomingBubble = Color(light: 0xE5E5EA, dark: 0x38383A)
    private static let outgoingBubbleText = Color.white
    private static let incomingBubbleText = Color(light: 0x000000, dark: 0xFFFFFF)

    static func bubble(isOutgoing: Bool) -> Color {
        isOutgoing ? outgoingBubble : incomingBubble
    }

    static func bubbleText(isOutgoing: Bool) -> Color {
        isOutgoing ? outgoingBubbleText : incomingBubbleText
    }

    /// `.secondary` is too faint on the accent-colored bubble, so a sent message's secondary text uses the bubble's
    /// text color at a higher opacity.
    static func bubbleSecondaryText(isOutgoing: Bool) -> AnyShapeStyle {
        isOutgoing ? AnyShapeStyle(outgoingBubbleText.opacity(0.85)) : AnyShapeStyle(.secondary)
    }

    /// The line beside a reply's quote. In a sent message it takes the text's color, since the bubble already has the
    /// accent color.
    static func replyQuoteLine(isOutgoing: Bool) -> Color {
        isOutgoing ? outgoingBubbleText : accent
    }

    /// The tint behind code. A sent message's code sits on a darkening tint, since a lightening one would take its white
    /// text below a readable contrast.
    static func codeTint(isOutgoing: Bool) -> Color {
        isOutgoing ? .black.opacity(0.12) : incomingBubbleText.opacity(0.12)
    }

    /// The tint of a link preview at the top of a bubble, which sets it apart from the text below.
    static func linkPreviewTint(isOutgoing: Bool) -> Color {
        isOutgoing ? .black.opacity(0.14) : incomingBubbleText.opacity(0.06)
    }

    /// The dark shade over an image that its time, a transfer's state, or the buttons at it are drawn on.
    static let imageShade = Color.black.opacity(0.45)

    /// A reaction's chip. The user's own has its fill, border and text in shades of the accent color.
    static func reactionFill(isOwn: Bool) -> Color {
        isOwn ? Color(light: 0xD6E6F5, dark: 0x20415D) : Color(light: 0xF3F3F6, dark: 0x2C2C2F)
    }

    static func reactionBorder(isOwn: Bool) -> Color {
        isOwn ? Color(light: 0x307ABD, dark: 0x5B9BD2) : Color(light: 0xD6D6D8, dark: 0x525254)
    }

    static func reactionText(isOwn: Bool) -> Color {
        isOwn ? Color(light: 0x1D5C94, dark: 0xC4E0F8) : Color(light: 0x444445, dark: 0xD5D5D5)
    }

    /// The dark shade behind words over a moving picture, which can be white.
    static let pictureCaptionShade = Color.black.opacity(0.65)

    /// The fills of a call's item in the menu bar and of its buttons, each dark enough for white text.
    static let callFill = Color(light: 0x1F7F35, dark: 0x1F7F35)
    static let callSharingFill = Color(light: 0x2B72BF, dark: 0x2B72BF)
    static let callWarningFill = Color(light: 0xA85600, dark: 0xA85600)
    static let hangUpFill = Color(light: 0xD92D24, dark: 0xD92D24)

    /// Behind a call's control that has nothing to tell, on a sent bubble, a received one or a window.
    static func callControlFill(isOnDark: Bool) -> Color {
        isOnDark ? .white.opacity(0.17) : .black.opacity(0.08)
    }

    static func callControlMark(isOnDark: Bool) -> Color {
        isOnDark ? .white : darkCallMark
    }

    /// Behind the microphone's button while the user is muted, which stands out from the others.
    static func callMutedFill(isOnDark: Bool) -> Color {
        isOnDark ? .white : Color(white: 0.33)
    }

    static func callMutedMark(isOnDark: Bool) -> Color {
        isOnDark ? darkCallMark : .white
    }

    private static let darkCallMark = Color(white: 0.11)

    /// Around a moving picture, and in place of one.
    static let pictureBackground = Color(white: 0.09)

    /// The line around the display or window the user shares, over whatever is on the screen.
    public static let sharedScreenBorder = Color(light: 0x3C8FE0, dark: 0x3C8FE0)

    /// A phone that stands for a running call, drawn on a window's background.
    static let callMark = Color(light: 0x28A745, dark: 0x30D158)
    static let missedCallMark = Color(light: 0xD92D24, dark: 0xFF6961)

    /// Text that tells of trouble with a call. On a sent bubble, orange would not stand out from the fill, so it takes the
    /// color of the bubble's text there.
    static func callWarningText(isOutgoing: Bool) -> Color {
        isOutgoing ? outgoingBubbleText : Color(light: 0xA04E00, dark: 0xFFA94D)
    }

    static func fileCard(isOutgoing: Bool) -> Color {
        isOutgoing ? .black.opacity(0.15) : Color(.textBackgroundColor)
    }
}

private extension Color {
    /// A color that follows the appearance it is drawn in, from `0xRRGGBB` values.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
}

private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
