import DuckoCore
import SwiftUI

struct TranscriptDetailView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openXMPPLink) private var openXMPPLink
    let state: TranscriptViewerState

    /// Whether the listed days can belong to more than one conversation, so that each entry names its own.
    private var listsSeveralConversations: Bool {
        if state.searchesAllConversations { return true }
        switch state.selection {
        case .account, .importSource: return true
        case .conversation, nil: return false
        }
    }

    /// The shown conversation's address, left out where the title already is that address.
    private var subtitle: String {
        guard let address = state.shownConversation?.jid.description, address != state.shownTitle else { return "" }
        return address
    }

    var body: some View {
        HSplitView {
            dayList
            messagePane
        }
        .navigationTitle(state.shownTitle ?? "Chat History")
        .navigationSubtitle(subtitle)
        // The text already names each file and why it failed, so the alert has no message of its own.
        .alert(state.transcriptAttachments.saveError ?? "", isPresented: Binding(
            get: { state.transcriptAttachments.saveError != nil },
            set: { if !$0 { state.transcriptAttachments.dismissSaveError() } }
        )) {
            Button("OK") {}
        }
    }

    // MARK: - Day List

    private var dayList: some View {
        let matchCounts = state.matchCounts
        let namesConversation = listsSeveralConversations
        return List(state.listedDays, id: \.self, selection: Binding(
            get: { state.selectedDay },
            set: { state.selectDay($0) }
        )) { day in
            let conversation = namesConversation ? state.conversation(withID: day.conversationID) : nil
            TranscriptDayRow(
                date: day.date,
                owner: conversation.map { conversation in
                    TranscriptDayRow.Owner(
                        conversation: conversation, title: state.title(for: conversation), avatarData: state.avatarData(for: conversation)
                    )
                },
                matchCount: matchCounts[day]
            )
        }
        .takesKeyboardOnClick()
        .frame(minWidth: 180, idealWidth: 220, maxWidth: 300)
    }

    // MARK: - Message Pane

    private var rows: [TranscriptRow] {
        TranscriptRows.history(
            items: state.timelineItems,
            positions: state.positions,
            details: TranscriptRows.Details(
                isGroupchat: state.shownConversation?.type == .groupchat,
                displayName: state.shownTitle ?? "",
                contactName: state.shownConversation.flatMap { state.contactName(for: $0) },
                ownName: state.shownConversation.map { environment.ownName(in: $0) } ?? "",
                searchResults: state.shownMatchIDs,
                searchQuery: state.trimmedKeyword,
                currentSearchResult: state.currentMatchID
            ),
            transfers: environment.fileTransferService.activeTransfers,
            liveSendState: { environment.chatService.liveSendState(messageID: $0) },
            sentFiles: state.transcriptAttachments.sentFiles
        )
    }

    private var messagePane: some View {
        VStack(spacing: 0) {
            if state.isFindBarVisible {
                MessageSearchBar(
                    text: Binding(
                        get: { state.keyword },
                        set: { state.setFindText($0) }
                    ),
                    matchTotal: state.matchTotal,
                    currentMatchNumber: state.currentMatchNumber,
                    // A search typed into the toolbar field keeps the cursor there.
                    focusesOnAppear: !state.searchesAllConversations,
                    showsProgress: state.isScanning,
                    onPrevious: { state.findPrevious() },
                    onNext: { state.findNext() },
                    onDone: state.endFind
                )

                Divider()
            }

            TranscriptListView(
                rows: rows,
                scroller: state.scroller,
                context: .history,
                transcriptAttachments: state.transcriptAttachments,
                bottomPadding: 16
            )
            .environment(\.openXMPPLink, openXMPPLink.from(state.shownConversation?.accountID))
            .overlay {
                if state.selectedDay == nil {
                    placeholder
                }
            }
        }
        .frame(minWidth: 300)
        .onChange(of: environment.chatService.messagesRevisions) { old, new in
            guard let id = state.selectedDay?.conversationID, old[id] != new[id] else { return }
            Task { await state.refreshDay() }
        }
    }

    /// What the message pane says while no day is open.
    @ViewBuilder
    private var placeholder: some View {
        if state.searchesAllConversations {
            if state.hasNoResults {
                ContentUnavailableView.search(text: state.trimmedKeyword)
            } else if state.isScanning {
                ProgressView("Searching…")
            }
        } else if state.isLoading {
            EmptyView()
        } else if state.allConversations.isEmpty {
            ContentUnavailableView(
                "No Chat History",
                systemImage: "bubble.left.and.text.bubble.right",
                description: Text("Conversations are kept here once you have exchanged messages.")
            )
        } else if state.selection == nil {
            ContentUnavailableView(
                "Select a Conversation",
                systemImage: "bubble.left.and.text.bubble.right",
                description: Text("Choose an account or a conversation from the sidebar to view its history.")
            )
        } else if state.days.isEmpty {
            ContentUnavailableView(
                "No Messages",
                systemImage: "bubble.left.and.text.bubble.right",
                description: Text("Nothing is stored for this conversation yet.")
            )
        }
    }
}

// MARK: - Day Row

private struct TranscriptDayRow: View {
    /// The conversation a day belongs to, as its row names it.
    struct Owner {
        let conversation: Conversation
        let title: String
        let avatarData: Data?
    }

    let date: Date
    /// Set where the listed days belong to several conversations.
    let owner: Owner?
    let matchCount: Int?

    private var dateText: String {
        date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
    }

    private var matchText: String? {
        matchCount.map { $0 == 1 ? "1 match" : "\($0) matches" }
    }

    var body: some View {
        HStack {
            if let owner {
                ConversationAvatarView(conversation: owner.conversation, title: owner.title, avatarData: owner.avatarData)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(owner?.title ?? dateText)
                    .singleLine()

                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .singleLine()
                }
            }
        }
    }

    /// Below a conversation's name, the date and the matches. Below a date, the matches.
    private var caption: String? {
        guard owner != nil else { return matchText }
        return [dateText, matchText].compactMap(\.self).joined(separator: " · ")
    }
}
