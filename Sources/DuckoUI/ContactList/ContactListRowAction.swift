import DuckoCore

/// A context-menu command of a contact-list row that `ContactListView` carries
/// out. The AppKit context menu (owned by `NSTableView` so it draws the native
/// row emphasis) routes these up to it, and it opens a contact's Contact Info
/// for a rename and a room's Settings window.
enum ContactListRowAction {
    case rename(Contact)
    case roomSettings(Conversation)
}
