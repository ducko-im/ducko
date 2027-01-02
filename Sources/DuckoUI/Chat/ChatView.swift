import DuckoCore
import SwiftUI

struct ChatView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ContactListWindowState.self) private var contactList
    @Environment(\.openChat) private var openChat
    @Environment(\.openWindow) private var openWindow
    let windowState: ChatWindowState
    let searchFieldFocusRequest: Int
    let messageField: MessageFieldReference
    @State private var fixedRoomJoin: FixedRoomJoin?

    var body: some View {
        VStack(spacing: 0) {
            if let conversation = windowState.conversation {
                ChatHeaderView(conversation: windowState.liveConversation ?? conversation, windowState: windowState)

                Divider()

                if windowState.isGroupchat {
                    RoomSubjectView(windowState: windowState)

                    Divider()
                }
            }

            RoomMembershipBanner(windowState: windowState) { fixedRoomJoin = $0 }

            OMEMOSetupBanner(windowState: windowState)

            IncomingFileTransferBanner()

            if windowState.isSearching {
                MessageSearchBar(
                    text: Bindable(windowState).searchText,
                    matchTotal: windowState.searchResults.count,
                    currentMatchNumber: windowState.currentSearchResultID.map { _ in windowState.currentSearchIndex + 1 },
                    focusRequest: searchFieldFocusRequest,
                    // A search starts at the newest match, at the bottom, and goes on to older ones.
                    nextMatchIsAbove: true,
                    onPrevious: windowState.findPrevious,
                    onNext: windowState.findNext,
                    onDone: windowState.dismissSearch
                )

                Divider()
            }

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    LoadHistoryErrorBanner(windowState: windowState)

                    // Squeezed to nothing, the list would lose its place at the newest message.
                    MessageListView(windowState: windowState)
                        .frame(minHeight: 24)

                    Divider()

                    // The transcript gives way first, so that the bars above the message field shrink only in a low window.
                    MessageInputView(windowState: windowState, reference: messageField)
                        .layoutPriority(1)
                }

                if windowState.isGroupchat, windowState.showParticipantSidebar {
                    Divider()

                    ParticipantSidebar(
                        roomJIDString: windowState.jidString,
                        roomNickname: windowState.liveConversation?.roomNickname,
                        accountID: windowState.accountID,
                        perform: windowState.performRoomAction,
                        onNicknameLateFailure: { windowState.lastSendError = $0.localizedDescription }
                    )
                    .transition(.move(edge: .trailing))
                }
            }
        }
        .fileDropTarget(windowState: windowState)
        .animation(.easeInOut(duration: 0.2), value: windowState.showParticipantSidebar)
        .sheet(item: $fixedRoomJoin) { join in
            JoinRoomForm(fixedJoin: join, onJoin: startJoin, onLateFailure: reportLateJoinFailure)
        }
    }

    /// This tab's own room is open already, so its join only has a bookmark error to report. Another room, the one that
    /// replaced this one, gets its chat as `OpenChatAction.joinStarted()` decides, and its bookmark error goes to Contacts.
    private func startJoin() -> (String, UUID, (any Error)?) -> Void {
        let openRoom = openChat.joinStarted()
        return { jidString, accountID, bookmarkError in
            guard !isOwnRoom(jidString, accountID: accountID) else {
                if let bookmarkError {
                    windowState.lastSendError = bookmarkError.localizedDescription
                }
                return
            }
            openRoom(jidString, accountID, nil)
            if let bookmarkError {
                presentFailureInContacts(bookmarkError, room: jidString, accountID: accountID)
            }
        }
    }

    /// Reports a join that failed after the sheet closed. This tab's banner shows its own room's refusal, and nothing
    /// here shows another room's, so that one goes to Contacts.
    private func reportLateJoinFailure(of jidString: String, accountID: UUID, error: any Error) {
        if isOwnRoom(jidString, accountID: accountID) {
            windowState.showRoomJoinFailure(error)
        } else {
            presentFailureInContacts(error, room: jidString, accountID: accountID)
        }
    }

    private func isOwnRoom(_ jidString: String, accountID: UUID) -> Bool {
        jidString == windowState.jidString && accountID == windowState.resolvedAccountID
    }

    private func presentFailureInContacts(_ error: any Error, room: String, accountID: UUID) {
        contactList.presentFailureInContacts(error, subject: room, accountID: accountID, environment: environment, openWindow: openWindow)
    }
}
