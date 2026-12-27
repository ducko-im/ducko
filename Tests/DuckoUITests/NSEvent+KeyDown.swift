import AppKit
import Testing

@MainActor
extension NSEvent {
    /// A press of a key in `window`.
    static func keyDown(_ keyCode: Int, characters: String, modifiers: ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try #require(keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(keyCode)
        ))
    }
}
