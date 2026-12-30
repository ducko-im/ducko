import AppKit
import SwiftUI
import Testing
@testable import DuckoUI

/// Text stays readable on the app's own colors, in either appearance (WCAG AA, 4.5:1 for text and 3:1 for other marks).
@MainActor
struct PaletteContrastTests {
    private struct RGB {
        let red: Double
        let green: Double
        let blue: Double

        /// WCAG relative luminance.
        var luminance: Double {
            func linear(_ channel: Double) -> Double {
                channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        /// This color laid over `background` at `alpha`.
        func composited(over background: RGB, alpha: Double) -> RGB {
            RGB(
                red: red * alpha + background.red * (1 - alpha),
                green: green * alpha + background.green * (1 - alpha),
                blue: blue * alpha + background.blue * (1 - alpha)
            )
        }

        func contrast(with other: RGB) -> Double {
            let (lighter, darker) = (max(luminance, other.luminance), min(luminance, other.luminance))
            return (lighter + 0.05) / (darker + 0.05)
        }
    }

    /// `color` in sRGB as `appearance` draws it, and its alpha.
    private static func resolve(_ color: Color, in appearance: NSAppearance.Name) throws -> (rgb: RGB, alpha: Double) {
        var resolved: NSColor?
        try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB)
        }
        let srgb = try #require(resolved)
        return (RGB(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent), srgb.alphaComponent)
    }

    /// They stand on the middle of the circle, whose color changes from top to bottom.
    @Test(arguments: [ColorScheme.light, .dark])
    func `an avatar's initials are readable on every color`(colorScheme: ColorScheme) throws {
        for colors in AvatarColors.all {
            let tones = colors.tones(in: colorScheme)
            let (top, bottom) = try (Self.resolve(tones.top, in: .aqua).rgb, Self.resolve(tones.bottom, in: .aqua).rgb)
            let initials = try Self.resolve(tones.initials, in: .aqua).rgb

            #expect(initials.contrast(with: top.composited(over: bottom, alpha: 0.5)) >= 4.5)
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func `a sent message's text is readable on its bubble`(appearance: NSAppearance.Name) throws {
        let fill = try Self.resolve(Palette.bubble(isOutgoing: true), in: appearance).rgb
        let text = try Self.resolve(Palette.bubbleText(isOutgoing: true), in: appearance).rgb

        #expect(text.contrast(with: fill) >= 4.5)
    }

    @Test(arguments: CallMenuBarItem.Tint.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func `the call's white text is readable on its menu bar item`(tint: CallMenuBarItem.Tint, appearance: NSAppearance.Name) throws {
        let fill = try Self.resolve(tint.fill, in: appearance).rgb

        #expect(RGB(red: 1, green: 1, blue: 1).contrast(with: fill) >= 4.5)
    }

    @Test(arguments: [true, false])
    func `what the button of a muted microphone shows is readable on its fill`(isOnDark: Bool) throws {
        let fill = try Self.resolve(Palette.callMutedFill(isOnDark: isOnDark), in: .aqua).rgb
        let mark = try Self.resolve(Palette.callMutedMark(isOnDark: isOnDark), in: .aqua).rgb

        #expect(mark.contrast(with: fill) >= 4.5)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [true, false])
    func `trouble with a call is readable on its bubble`(appearance: NSAppearance.Name, isOutgoing: Bool) throws {
        let fill = try Self.resolve(Palette.bubble(isOutgoing: isOutgoing), in: appearance).rgb
        let text = try Self.resolve(Palette.callWarningText(isOutgoing: isOutgoing), in: appearance).rgb

        #expect(text.contrast(with: fill) >= 4.5)
    }

    @Test func `words over a moving picture are readable also when it is white`() throws {
        let white = RGB(red: 1, green: 1, blue: 1)
        let shade = try Self.resolve(Palette.pictureCaptionShade, in: .aqua)

        #expect(white.contrast(with: shade.rgb.composited(over: white, alpha: shade.alpha)) >= 4.5)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func `a sent message's code is readable on its tint`(appearance: NSAppearance.Name) throws {
        let fill = try Self.resolve(Palette.bubble(isOutgoing: true), in: appearance).rgb
        let tint = try Self.resolve(Palette.codeTint(isOutgoing: true), in: appearance)
        let text = try Self.resolve(Palette.bubbleText(isOutgoing: true), in: appearance).rgb

        #expect(text.contrast(with: tint.rgb.composited(over: fill, alpha: tint.alpha)) >= 4.5)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func `the line beside the quote in a sent reply stands out on its bubble`(appearance: NSAppearance.Name) throws {
        let fill = try Self.resolve(Palette.bubble(isOutgoing: true), in: appearance).rgb
        let line = try Self.resolve(Palette.replyQuoteLine(isOutgoing: true), in: appearance).rgb

        #expect(line.contrast(with: fill) >= 3)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [true, false])
    func `a reaction's count is readable on its chip`(appearance: NSAppearance.Name, isOwn: Bool) throws {
        let fill = try Self.resolve(Palette.reactionFill(isOwn: isOwn), in: appearance).rgb
        let text = try Self.resolve(Palette.reactionText(isOwn: isOwn), in: appearance).rgb

        #expect(text.contrast(with: fill) >= 4.5)
    }

    /// The border tells the user's own reaction apart, inside against its fill and outside against the window.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func `the border of the user's own reaction stands out on both of its sides`(appearance: NSAppearance.Name) throws {
        let border = try Self.resolve(Palette.reactionBorder(isOwn: true), in: appearance).rgb
        let fill = try Self.resolve(Palette.reactionFill(isOwn: true), in: appearance).rgb
        let window = try Self.resolve(Color(nsColor: .windowBackgroundColor), in: appearance).rgb

        #expect(border.contrast(with: fill) >= 3)
        #expect(border.contrast(with: window) >= 3)
    }
}
