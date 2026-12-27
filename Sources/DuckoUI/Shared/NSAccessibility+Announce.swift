import AppKit

@MainActor
public extension NSAccessibility {
    /// Has VoiceOver say `text` at once, wherever its cursor is. For what appears where nobody moved it to.
    static func announce(_ text: String) {
        post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }
}
