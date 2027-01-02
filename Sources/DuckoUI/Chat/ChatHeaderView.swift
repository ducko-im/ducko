import DuckoCore
import SwiftUI

struct ChatHeaderView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(TranscriptScope.self) private var transcriptScope
    @Environment(\.openWindow) private var openWindow
    let conversation: Conversation
    var windowState: ChatWindowState?

    private var connectionState: AccountService.ConnectionState {
        conversation.accountID.flatMap { environment.accountService.connectionStates[$0] } ?? .disconnected
    }

    private var isOffline: Bool {
        switch connectionState {
        case .connected, .connecting: false
        case .disconnected, .error: true
        }
    }

    private var isGroupchat: Bool {
        conversation.type == .groupchat
    }

    /// A MUC private message — `room@conf/nick`, persisted as `type == .chat` with an
    /// occupant nickname. The occupant isn't a roster contact, so it gets no roster
    /// presence dot and no Get Info entry.
    private var isMUCPrivateMessage: Bool {
        !isGroupchat && conversation.occupantNickname != nil
    }

    private var participantCount: Int {
        guard let accountID = conversation.accountID else { return 0 }
        return environment.chatService.participantCount(forRoomJIDString: conversation.jid.description, accountID: accountID)
    }

    private var roomFlags: Set<RoomFlag> {
        guard let accountID = conversation.accountID else { return [] }
        return environment.chatService.roomFlags(forRoomJIDString: conversation.jid.description, accountID: accountID)
    }

    private var contact: Contact? {
        // Resolve within the conversation's own account; the unscoped lookup returns the
        // first match across accounts, which can be the wrong one when the same peer JID
        // is on two accounts. Imported conversations have no account — fall back.
        guard let accountID = conversation.accountID else {
            return environment.rosterService.contact(jidString: conversation.jid.description)
        }
        return environment.rosterService.contact(jidString: conversation.jid.description, accountID: accountID)
    }

    /// The contact as the header shows it. Unlike the presence, the name and photo stay while the account is disconnected.
    private var knownContact: Contact? {
        windowState?.knownContact ?? contact
    }

    private var chatName: String {
        conversation.title(with: knownContact)
    }

    private var isShowingDeviceFingerprints: Binding<Bool> {
        windowState.map { Bindable($0).isShowingDeviceFingerprints } ?? .constant(false)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if isGroupchat {
                    roomIdentity
                } else if isMUCPrivateMessage {
                    occupantIdentity
                } else {
                    peerIdentity
                }

                Spacer()

                trailingButtons
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .task(id: windowState?.callSupportKey) {
                await windowState?.refreshCallSupport()
            }

            if isOffline {
                disconnectedStrip
            }
        }
    }

    // MARK: - Identity

    private var roomIdentity: some View {
        VStack(alignment: .leading, spacing: 2) {
            title(chatName, marks: ConversationMarks(conversation: conversation))

            if let membership = RoomCaption.membership(of: conversation, chatService: environment.chatService), membership != .joined {
                Text(membership.displayText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .singleLine()
                    .accessibilityIdentifier("room-membership-state")
            } else if participantCount > 0 {
                HStack(spacing: 4) {
                    Text(participantCount.counted("participant", "participants"))
                    if roomFlags.contains(.nonAnonymous) {
                        Text("·")
                        Text("non-anonymous")
                    }
                    if roomFlags.contains(.logged) {
                        Text("·")
                        Text("logged")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var occupantIdentity: some View {
        HStack(spacing: 8) {
            AvatarView(nickname: conversation.occupantNickname ?? chatName)

            VStack(alignment: .leading, spacing: 2) {
                title(chatName, marks: ConversationMarks(conversation: conversation))
                Text("Private message")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var peerIdentity: some View {
        // A chat with a non-roster peer has no subscription to reason from, so its
        // presence is genuinely unknown rather than offline. Reads are scoped to the
        // conversation's own account so a same-JID peer on two accounts shows the right one.
        let display = contact.map {
            ContactPresenceDisplay.resolve(for: $0, presenceService: environment.presenceService)
        } ?? .unknown
        let statusMessage: String? = if let accountID = conversation.accountID {
            environment.presenceService.statusMessage(for: conversation.jid, accountID: accountID)
        } else {
            environment.presenceService.statusMessage(for: conversation.jid)
        }
        let idleSince = conversation.accountID.flatMap { environment.presenceService.idleSince(for: conversation.jid, accountID: $0) }

        return HStack(spacing: 8) {
            AvatarView(imageData: knownContact?.avatarData, name: chatName, address: conversation.jid.description)

            VStack(alignment: .leading, spacing: 2) {
                title(
                    chatName,
                    marks: ConversationMarks(isBlocked: knownContact?.isBlocked == true, isMuted: conversation.isMuted)
                )

                HStack(spacing: 4) {
                    PresenceIndicator(display: display)

                    Text(joiningLines: statusMessage ?? display.label)
                        .singleLine()

                    if let idleSince {
                        IdleTimeLabel(since: idleSince, style: .spelledOut)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    /// The headline with the chat's marks after it, as one element whose value says what the marks show.
    private func title(_ text: String, marks: ConversationMarks) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(text)
                .font(.headline)
                .singleLine()

            marks.font(.headline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(marks.accessibilityValue())
        .accessibilityIdentifier("chat-header-title")
    }

    // MARK: - Trailing Buttons

    @ViewBuilder
    private var trailingButtons: some View {
        if let windowState {
            CallButton(state: windowState.callButtonState) { callID in
                Task { await windowState.placeCall(answering: callID) }
            }
        }

        if let contactInfoRef = conversation.contactInfoRef {
            Button {
                openWindow(id: "contact-info", value: contactInfoRef)
            } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Contact Info")
            .accessibilityIdentifier("contact-info-button")
        }

        Button {
            transcriptScope.request(ConversationRef(conversation: conversation))
            openWindow(id: "transcripts")
        } label: {
            Image(systemName: "clock")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("History")
        .accessibilityIdentifier("history-button")

        // A room's private chat is never encrypted, so its menu only offers to switch off encryption it still has on.
        if let accountID = conversation.accountID, !isMUCPrivateMessage || conversation.encryptionEnabled {
            Menu {
                Button(conversation.encryptionEnabled ? "Disable Encryption" : "Enable Encryption") {
                    Task {
                        try? await environment.chatService.setEncryptionEnabled(
                            !conversation.encryptionEnabled,
                            for: conversation.id, accountID: accountID
                        )
                    }
                }
                if !isMUCPrivateMessage {
                    Button("Device Fingerprints…") {
                        windowState?.isShowingDeviceFingerprints = true
                    }
                }
            } label: {
                // On the menu itself, the label would leave the symbol's own "lock" or "unlock" in its place.
                Image(systemName: conversation.encryptionEnabled ? "lock.fill" : "lock.open")
                    .accessibilityLabel("Encryption")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            // As wide as the menu is with the open lock, the wider symbol, so that switching encryption moves no button
            // beside it. Room reserved around the symbol in the label has no effect, because the menu draws the bare symbol.
            .frame(minWidth: 36, alignment: .leading)
            // A borderless menu draws its label in the tint and ignores a foreground style.
            .tint(conversation.encryptionEnabled ? Color.green : .secondary)
            .tooltip("Encryption")
            .accessibilityValue(conversation.encryptionEnabled ? "On" : "Off")
            .accessibilityIdentifier("encryption-menu")
            .sheet(isPresented: isShowingDeviceFingerprints) {
                DeviceFingerprintsSheet(
                    peerJID: conversation.jid.description,
                    peerName: chatName,
                    isRoom: isGroupchat,
                    accountID: accountID,
                    windowState: windowState
                )
            }
        }

        if isGroupchat, let windowState {
            Button {
                windowState.showParticipantSidebar.toggle()
            } label: {
                Image(systemName: "person.2")
                    .foregroundStyle(windowState.showParticipantSidebar ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .tooltip("Participants")
            .accessibilityLabel("Participants")
            .accessibilityIdentifier("toggle-participant-sidebar")
        }
    }

    // MARK: - Disconnected Strip

    private var disconnectedStrip: some View {
        Text("You're offline. Messages can't be sent until you're connected.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.12))
            .accessibilityIdentifier("disconnected-strip")
    }
}
