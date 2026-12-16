import AppKit

/// The frame around the contacts of the group a dragged contact would be dropped in, edge to edge below the group's
/// highlighted header. Drawing is the only hook, so it is a view subclass.
final class ContactListDropOutline: NSView {
    /// The color of the drop highlight: the header's fill and this outline.
    static let color = NSColor.selectedContentBackgroundColor

    override var isFlipped: Bool {
        true
    }

    /// The sides and bottom only: the header's fill above closes the frame at the top.
    override func draw(_ dirtyRect: NSRect) {
        let width: CGFloat = 2
        Self.color.setFill()
        NSRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height).fill()
        NSRect(x: bounds.maxX - width, y: bounds.minY, width: width, height: bounds.height).fill()
        NSRect(x: bounds.minX, y: bounds.maxY - width, width: bounds.width, height: width).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func isAccessibilityElement() -> Bool {
        false
    }
}
