import AppKit
import DuckoCore
import SwiftUI

/// The call's item in the menu bar: a colored pill with symbols and what the call is doing.
struct CallMenuBarItem: Equatable {
    enum Tint: CaseIterable {
        case call
        /// While the user shares a screen.
        case sharing
        case warning

        var fill: Color {
            switch self {
            case .call: Palette.callFill
            case .sharing: Palette.callSharingFill
            case .warning: Palette.callWarningFill
            }
        }
    }

    let text: String
    /// Says that the user is muted or shares a screen, both if need be, which the color leaves open. A phone stands for neither.
    let symbols: [String]
    let tint: Tint
    let accessibilityLabel: String

    init(text: String, symbols: [String], tint: Tint, accessibilityLabel: String) {
        self.text = text
        self.symbols = symbols
        self.tint = tint
        self.accessibilityLabel = accessibilityLabel
    }

    /// Nil while `call`, with the person named `name`, only rings here, since the ringing panel shows that.
    init?(call: Call, name: String, at date: Date) {
        guard let status = CallStatus(call), status.hasControls else { return nil }
        let warning = CallWarning(call)
        let text = warning?.text ?? status.text(at: date)
        let spoken = warning?.text ?? status.spokenText(at: date)
        // While the user speaks unheard, the text itself says that they are muted.
        let spokenMute = call.isMuted && !call.isSpeakingWhileMuted ? ", muted" : ""
        let sharing = call.screen.flatMap { $0.isOn ? $0.kind : nil }
        let symbols = [call.isMuted ? "mic.slash.fill" : nil, sharing == nil ? nil : "rectangle.inset.filled.and.person.filled"].compactMap(\.self)
        let spokenSharing = switch sharing {
        case .display: ", sharing your screen"
        case .window: ", sharing a window"
        case nil: ""
        }
        self.init(
            text: text, symbols: symbols.isEmpty ? ["phone.fill"] : symbols,
            tint: warning != nil ? .warning : sharing != nil ? .sharing : .call,
            accessibilityLabel: "Call with \(name), \(spoken)\(spokenMute)\(spokenSharing)"
        )
    }

    // MARK: - Image

    private static let height: CGFloat = 20
    private static let padding: CGFloat = 8
    private static let spacing: CGFloat = 5
    private static let cornerRadius: CGFloat = 6

    /// The pill as an image that keeps its color. The menu bar draws a SwiftUI label's shapes and colors as a template.
    @MainActor var image: NSImage {
        let title = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
        ])
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium).applying(.init(paletteColors: [.white]))
        let icons = symbols.compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) }
        let titleSize = title.size()
        let fill = NSColor(tint.fill)
        let width = icons.reduce(2 * Self.padding + titleSize.width) { $0 + $1.size.width + Self.spacing }
        let size = NSSize(width: width.rounded(.up), height: Self.height)
        let image = NSImage(size: size, flipped: false) { bounds in
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
            var x = Self.padding
            for icon in icons {
                icon.draw(in: NSRect(x: x, y: (bounds.height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
                x += icon.size.width + Self.spacing
            }
            title.draw(at: NSPoint(x: x, y: (bounds.height - titleSize.height) / 2))
            return true
        }
        image.isTemplate = false
        return image
    }
}
