import DuckoCore
import SwiftUI

/// The colors of an avatar without a photo: a circle that gets darker toward its bottom, and initials in the same hue. The
/// shades are those of Tailwind CSS (MIT license), as Display P3.
struct AvatarColors: Equatable {
    struct Tones: Equatable {
        let top: Color
        let bottom: Color
        let initials: Color
    }

    /// Where the color stands on the XEP-0392 hue circle, going by its shade 500.
    let hue: Double
    private let shade200: UInt32
    private let shade400: UInt32
    private let shade700: UInt32
    private let shade900: UInt32

    /// The color nearest to the XEP-0392 hue of the person's bare address, or of the nickname of a room's occupant.
    static func of(_ address: String) -> AvatarColors {
        nearest(to: ConsistentColorHue.hue(for: address))
    }

    static func nearest(to hue: Double) -> AvatarColors {
        func distance(_ colors: AvatarColors) -> Double {
            let difference = abs(colors.hue - hue)
            return min(difference, 360 - difference)
        }
        return all.min { distance($0) < distance($1) } ?? all[0]
    }

    func tones(in colorScheme: ColorScheme) -> Tones {
        let (top, bottom, initials) = colorScheme == .dark ? (shade700, shade900, shade200) : (shade200, shade400, shade900)
        return Tones(top: Self.color(top), bottom: Self.color(bottom), initials: Self.color(initials))
    }

    private static func color(_ rgb: UInt32) -> Color {
        let part = { (shift: UInt32) in Double(rgb >> shift & 0xFF) / 255 }
        return Color(.displayP3, red: part(16), green: part(8), blue: part(0))
    }

    static let all = [
        AvatarColors(hue: 6.0, shade200: 0xF7CED3, shade400: 0xF06E80, shade700: 0xB6143A, shade900: 0x7F1B37), // rose
        AvatarColors(hue: 11.2, shade200: 0xF7CCCB, shade400: 0xEE6E6C, shade700: 0xB11E1B, shade900: 0x77221F), // red
        AvatarColors(hue: 23.5, shade200: 0xF9D8AD, shade400: 0xF28F36, shade700: 0xBA420D, shade900: 0x753017), // orange
        AvatarColors(hue: 40.1, shade200: 0xFAE792, shade400: 0xF5BC1E, shade700: 0xAD540D, shade900: 0x723715), // amber
        AvatarColors(hue: 55.6, shade200: 0xFCF094, shade400: 0xF5C90F, shade700: 0x9C630F, shade900: 0x6C4018), // yellow
        AvatarColors(hue: 114.9, shade200: 0xDFF8A4, shade400: 0xABE435, shade700: 0x557C18, shade900: 0x3C531B), // lime
        AvatarColors(hue: 133.3, shade200: 0xC6F6D2, shade400: 0x66DC7E, shade700: 0x33803F, shade900: 0x26532F), // green
        AvatarColors(hue: 147.2, shade200: 0xB6F2D2, shade400: 0x55D197, shade700: 0x2A7858, shade900: 0x1E4D3C), // emerald
        AvatarColors(hue: 174.7, shade200: 0xACF4E4, shade400: 0x52D2BE, shade700: 0x2C766F, shade900: 0x234D4A), // teal
        AvatarColors(hue: 219.6, shade200: 0xB4F1FB, shade400: 0x4BD0EE, shade700: 0x2A7391, shade900: 0x244D62), // cyan
        AvatarColors(hue: 241.8, shade200: 0xC1E5FC, shade400: 0x4EB9FA, shade700: 0x2167A3, shade900: 0x1D496D), // sky
        AvatarColors(hue: 256.7, shade200: 0xC4DAFC, shade400: 0x65A0FD, shade700: 0x2346DD, shade900: 0x233889), // blue
        AvatarColors(hue: 266.2, shade200: 0xC9D2FC, shade400: 0x7E86FB, shade700: 0x402ECF, shade900: 0x302C80), // indigo
        AvatarColors(hue: 274.5, shade200: 0xDCD6FC, shade400: 0xA185FC, shade700: 0x6615DE, shade900: 0x471A94), // violet
        AvatarColors(hue: 282.1, shade200: 0xE6D5FD, shade400: 0xB87EFE, shade700: 0x7711D2, shade900: 0x521B86), // purple
        AvatarColors(hue: 299.2, shade200: 0xF0D1FC, shade400: 0xDD72FA, shade700: 0x9914B1, shade900: 0x691D74), // fuchsia
        AvatarColors(hue: 346.4, shade200: 0xF5D0E7, shade400: 0xE96EB3, shade700: 0xB51A5B, shade900: 0x7B1E42) // pink
    ]
}
