import DuckoCore
import SwiftUI

struct MessageListView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(CallVideoModel.self) private var callVideo: CallVideoModel?
    @Environment(\.openXMPPLink) private var openXMPPLink
    let windowState: ChatWindowState

    var body: some View {
        TranscriptListView(
            rows: rows,
            scroller: windowState.scroller,
            context: .chat(windowState),
            transcriptAttachments: windowState.transcriptAttachments,
            accessibilityIdentifier: "message-list",
            restsShortContentAtEnd: true,
            bottomPadding: 8,
            showsJumpToNewest: true,
            onNearOldest: { Task { await windowState.loadOlderMessages() } }
        )
        .environment(\.openXMPPLink, openXMPPLink.from(windowState.resolvedAccountID))
        .onChange(of: olderPageRetryKey, initial: true) {
            guard windowState.canLoadAwaitedOlderPage else { return }
            Task { await windowState.loadOlderMessages() }
        }
    }

    /// Keyed to the window state rather than a Bool: tabs share this view, so switching between two waiting tabs would
    /// not change a Bool.
    private var olderPageRetryKey: ObjectIdentifier? {
        windowState.canLoadAwaitedOlderPage ? ObjectIdentifier(windowState) : nil
    }

    /// Built in `body`, so that observation tracks everything a row draws from.
    private var rows: [TranscriptRow] {
        TranscriptRows.chat(
            items: windowState.timelineItems,
            details: TranscriptRows.Details(
                isGroupchat: windowState.isGroupchat,
                displayName: windowState.displayName,
                contactName: windowState.knownContact?.displayName,
                ownName: windowState.liveConversation.map { environment.ownName(in: $0) } ?? "",
                searchResults: Set(windowState.searchResults),
                searchQuery: windowState.searchResultsQuery,
                currentSearchResult: windowState.currentSearchResultID,
                showsTopSlot: windowState.conversation != nil && !windowState.isLoading && !windowState.hasReachedEnd,
                isLoadingOlder: windowState.isLoadingOlder,
                newMessagesStart: windowState.newMessagesStart,
                editing: windowState.editingMessage.map { ($0.id, windowState.editText) },
                listedMessageID: windowState.reactions.listedMessageID,
                callStatuses: Dictionary(environment.callService.calls.compactMap { call in
                    CallStatus(call).map { (call.messageID, $0) }
                }, uniquingKeysWith: { _, last in last }),
                callNotices: callVideo?.isWindowOpen == true ? [:] : Dictionary(environment.callService.calls.compactMap { call in
                    CallNotice(call).map { (call.messageID, $0) }
                }, uniquingKeysWith: { _, last in last }),
                lastEndedCall: environment.callService.lastEnded.map { ($0.messageID, $0.record) }
            ),
            transfers: TranscriptRows.Transfers(
                all: environment.fileTransferService.activeTransfers,
                sending: windowState.sendingTransfers,
                receiving: windowState.receivingTransfers,
                isRunning: { environment.fileTransferService.isTransferRunning(id: $0) }
            ),
            liveSendState: { environment.chatService.liveSendState(messageID: $0) },
            linkPreview: { windowState.linkPreview(for: $0) },
            sentFiles: windowState.transcriptAttachments.sentFiles
        )
    }
}
