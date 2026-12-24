import DuckoCore
import SwiftUI

/// The Join Room window: the account's rooms above the join fields. A join opens the room's chat and closes the window.
/// Contacts opens when it has something to show: a bookmark update that failed after the join, or a join that failed
/// after the window closed. A failed join otherwise keeps the window open with the error.
public struct JoinRoomWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(\.openChat) private var openChat
    @Environment(\.openWindow) private var openWindow
    @State private var directory = RoomDirectoryModel()

    public init() {}

    public var body: some View {
        JoinRoomForm(directory: directory) { jidString, accountID, bookmarkError in
            openChat.afterJoining(jidString, accountID: accountID)
            if let bookmarkError {
                contactList.presentFailureInContacts(
                    bookmarkError, subject: jidString, accountID: accountID, environment: environment, openWindow: openWindow
                )
            }
        } onLateFailure: { jidString, accountID, error in
            // With no membership banner here, even the room's refusal shows in Contacts.
            contactList.presentFailureInContacts(
                error, subject: jidString, accountID: accountID, environment: environment, openWindow: openWindow
            )
        }
        .containerAccessibilityIdentifier("join-room-window")
    }
}
