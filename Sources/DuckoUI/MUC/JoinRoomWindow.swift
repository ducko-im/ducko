import DuckoCore
import SwiftUI

/// The Join Room window: the account's rooms above the join fields. A join opens the room's chat and closes the window.
/// Contacts opens when it has something to show: a bookmark update that failed after the join, the settings of a room
/// the join created, or a join that failed after the window closed. A failed join otherwise keeps the window open
/// with the error.
public struct JoinRoomWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(\.openChat) private var openChat
    @Environment(\.openWindow) private var openWindow
    @State private var directory = RoomDirectoryModel()

    public init() {}

    public var body: some View {
        JoinRoomForm(directory: directory) { jidString, accountID, bookmarkError in
            openChat(jidString, accountID: accountID)
            if let bookmarkError {
                contactList.presentFailureInContacts(
                    bookmarkError, subject: jidString, accountID: accountID, environment: environment, openWindow: openWindow
                )
            } else if needsRoomSettings(jidString, accountID: accountID) {
                openWindow(id: "contacts")
            }
        } onLateFailure: { jidString, accountID, error in
            // With no membership banner here, even the room's refusal shows in Contacts.
            contactList.presentFailureInContacts(
                error, subject: jidString, accountID: accountID, environment: environment, openWindow: openWindow
            )
        }
        .containerAccessibilityIdentifier("join-room-window")
    }

    /// Whether the join created the room, whose settings Contacts presents. An open Contacts window may have taken the
    /// mark and presented them already.
    private func needsRoomSettings(_ jidString: String, accountID: UUID) -> Bool {
        if environment.chatService.isRoomNewlyCreated(jidString: jidString, accountID: accountID) { return true }
        guard case let .roomSettings(room)? = contactList.activeRowSheet else { return false }
        return room.accountID == accountID && room.jid.description.caseInsensitiveCompare(jidString) == .orderedSame
    }
}
