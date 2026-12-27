import AppKit

extension NSPanel {
    /// A panel that shows nothing but its content, over any app and whether or not Ducko is hidden. Without a title bar it
    /// cannot take the keyboard, and as a panel that activates nothing its buttons work from any app.
    static func bare(titled title: String) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = title
        // Otherwise showing it brings a hidden Ducko back with all its windows.
        panel.canHide = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        return panel
    }
}
