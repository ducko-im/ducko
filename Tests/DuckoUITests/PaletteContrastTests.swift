import AppKit
import SwiftUI
import Testing
@testable import DuckoUI

/// A sent message's text and code stay readable on its bubble, in either appearance (WCAG AA, 4.5:1 for text).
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

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func `a sent message's text is readable on its bubble`(appearance: NSAppearance.Name) throws {
        let fill = try Self.resolve(Palette.bubble(isOutgoing: true), in: appearance).rgb
        let text = try Self.resolve(Palette.bubbleText(isOutgoing: true), in: appearance).rgb

        #expect(text.contrast(with: fill) >= 4.5)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func `a sent message's code is readable on its tint`(appearance: NSAppearance.Name) throws {
        let fill = try Self.resolve(Palette.bubble(isOutgoing: true), in: appearance).rgb
        let tint = try Self.resolve(Palette.codeTint(isOutgoing: true), in: appearance)
        let text = try Self.resolve(Palette.bubbleText(isOutgoing: true), in: appearance).rgb

        #expect(text.contrast(with: tint.rgb.composited(over: fill, alpha: tint.alpha)) >= 4.5)
    }
}
