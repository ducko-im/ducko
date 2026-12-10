import DuckoCore

/// A surface a contact-list row's context menu can present. The AppKit context
/// menu (owned by `NSTableView` so it draws the native row emphasis) routes
/// these up to `ContactListView`, which opens a contact's Contact Info for a
/// rename and owns the `.sheet(item:)` for a room's settings.
enum ContactListRowSheet: Identifiable {
    case rename(Contact)
    case roomSettings(Conversation)

    var id: String {
        switch self {
        case let .rename(contact): "rename-\(contact.id)"
        case let .roomSettings(conversation): "room-settings-\(conversation.id)"
        }
    }
}
