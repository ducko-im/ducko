import DuckoCore

/// A window a contact-list row's context menu can open. The AppKit context
/// menu (owned by `NSTableView` so it draws the native row emphasis) routes
/// these up to `ContactListView`, which opens a contact's Contact Info for a
/// rename and a room's Settings window.
enum ContactListRowSheet {
    case rename(Contact)
    case roomSettings(Conversation)
}
