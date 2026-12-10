import CoreGraphics

/// Where a task window opens: right of the Contacts window and top-aligned with it, on its left when the right side
/// lacks room, and centered when Contacts is closed. Frames are in AppKit's screen coordinates, whose origin is at the
/// bottom left of the primary screen.
public enum BesideContactsPlacement {
    static let gap: CGFloat = 12

    /// The frame for a window of `size` beside `contacts`, kept inside `visibleFrame`, the visible frame of the screen
    /// holding Contacts. When neither side has room, the window goes on the right, pushed back inside the screen.
    public static func frame(size: CGSize, contacts: CGRect?, visibleFrame: CGRect) -> CGRect {
        guard let contacts else {
            return CGRect(
                x: visibleFrame.midX - size.width / 2, y: visibleFrame.midY - size.height / 2,
                width: size.width, height: size.height
            )
        }
        let right = contacts.maxX + gap
        let left = contacts.minX - gap - size.width
        let x = if right + size.width <= visibleFrame.maxX {
            right
        } else if left >= visibleFrame.minX {
            left
        } else {
            max(visibleFrame.minX, visibleFrame.maxX - size.width)
        }
        let y = max(visibleFrame.minY, contacts.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}
