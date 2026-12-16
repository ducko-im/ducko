import AppKit

/// A contact list row. A group header a dragged contact would be dropped on fills edge to edge in the color of the drop
/// outline around the group's contacts, which AppKit's own drop highlight does not match. Drawing is the only hook, so
/// it is a view subclass.
final class ContactListRowView: NSTableRowView {
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        ContactListDropOutline.color.setFill()
        bounds.fill()
    }
}
