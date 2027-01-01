import DuckoCore
import SwiftUI

/// The Join Room window: the account's rooms above the join fields. A join opens the room's chat and closes the window.
/// Once a newer link was opened while it ran, the chat only gets a tab instead, and a form that link filled in stays.
/// Contacts opens when it has something to show: a bookmark update that failed after the join, or a join that failed
/// after the window closed or a newer link replaced the form. A failed join otherwise keeps the window open with the
/// error. A `RoomPrefill` replaces the form with one that is filled in, without the rooms, until the window closes.
public struct JoinRoomWindow: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(WindowPrefills.self) private var prefills
    @Environment(\.openChat) private var openChat
    @Environment(\.openWindow) private var openWindow
    @State private var directory = RoomDirectoryModel()

    public init() {}

    public var body: some View {
        // Held here, since a newer link or a closed window can change the prefill before the join ends.
        let prefill = prefills.room
        JoinRoomForm(directory: directory, prefill: prefill) {
            let openRoom = openChat.joinStarted()
            return { jidString, accountID, bookmarkError in
                openRoom(jidString, accountID, prefill?.draft)
                if let bookmarkError {
                    contactList.presentFailureInContacts(
                        bookmarkError, subject: jidString, accountID: accountID, environment: environment, openWindow: openWindow
                    )
                }
            }
        } onLateFailure: { jidString, accountID, error in
            // With no membership banner here, even the room's refusal shows in Contacts.
            contactList.presentFailureInContacts(
                error, subject: jidString, accountID: accountID, environment: environment, openWindow: openWindow
            )
        }
        .id(prefill?.id)
        .containerAccessibilityIdentifier("join-room-window")
        // Outside the form's identity, so a form replaced by a newer prefill doesn't clear that one.
        .onDisappear { prefills.room = nil }
    }
}
