import DuckoCore
import SwiftUI

struct ChatView: View {
    let windowState: ChatWindowState
    let searchFieldFocusRequest: Int
    let messageField: MessageFieldReference
    @State private var roomJoinRetry: RoomJoinRetry?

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

            RoomMembershipBanner(windowState: windowState) { roomJoinRetry = $0 }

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

                    MessageListView(windowState: windowState)

                    TransferProgressView(accountID: windowState.resolvedAccountID)

                    Divider()

                    MessageInputView(windowState: windowState, reference: messageField)
                }

                if windowState.isGroupchat, windowState.showParticipantSidebar {
                    Divider()

                    ParticipantSidebar(
                        roomJIDString: windowState.jidString,
                        roomNickname: windowState.liveConversation?.roomNickname,
                        accountID: windowState.accountID,
                        onNicknameLateFailure: { windowState.lastSendError = $0.localizedDescription }
                    )
                    .transition(.move(edge: .trailing))
                }
            }
        }
        .fileDropTarget(windowState: windowState)
        .animation(.easeInOut(duration: 0.2), value: windowState.showParticipantSidebar)
        // The room's tab is open already, so a join only has its bookmark error to report, or its own error when it
        // failed after the sheet closed.
        .sheet(item: $roomJoinRetry) { retry in
            JoinRoomForm(retry: retry) { _, _, bookmarkError in
                if let bookmarkError {
                    windowState.lastSendError = bookmarkError.localizedDescription
                }
            } onLateFailure: { _, _, error in
                windowState.showRoomJoinFailure(error)
            }
        }
    }
}
