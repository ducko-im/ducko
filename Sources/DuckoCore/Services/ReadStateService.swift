import DuckoXMPP
import Foundation
import Logging

/// Shares how far each chat was read with the user's other devices, through the private node of Message Displayed
/// Synchronization (XEP-0490). `ChatService` holds the positions and applies them. This service reads the node, takes its
/// notifications and publishes to it.
@MainActor
public final class ReadStateService {
    /// What is known of the account's node on its present connection.
    private struct NodeState {
        /// Tells the connection apart from earlier ones.
        let id = UUID()
        /// Whether the node was read, without which nothing is published: it can hold a later position.
        var isRead = false
        /// How many notifications named each chat. One is never older than the node as it was read, so it wins.
        var notifications: [JID: Int] = [:]
    }

    /// Whether read state is shared at all. A `ducko` command shares none.
    public var syncsReadState = false

    private var nodes: [UUID: NodeState] = [:]
    /// The conversations whose position is being published, each with whether it was read further meanwhile.
    private var publishing: [UUID: Bool] = [:]
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]
    private weak var accountService: AccountService?
    private weak var chatService: ChatService?
    private let log = Logger(label: "im.ducko.core.readstateservice")

    public init() {}

    // MARK: - Wiring

    func setAccountService(_ service: AccountService) {
        accountService = service
    }

    func setChatService(_ service: ChatService) {
        chatService = service
        service.onReadHere = { [weak self] conversationID, accountID in
            self?.publishPosition(of: conversationID, accountID: accountID)
        }
        service.onCatchUpEnded = { [weak self] accountID in
            self?.startTask { await $0.publishPositions(accountID: accountID) }
        }
    }

    // MARK: - Lifecycle

    func purgeAccount(_ accountID: UUID) {
        nodes.removeValue(forKey: accountID)
    }

    func takePendingTasks() -> [Task<Void, Never>] {
        let tasks = Array(pendingTasks.values)
        pendingTasks.removeAll()
        return tasks
    }

    private func startTask(_ work: @escaping @MainActor (ReadStateService) async -> Void) {
        let taskID = UUID()
        pendingTasks[taskID] = Task { [weak self] in
            defer { self?.pendingTasks[taskID] = nil }
            guard let self else { return }
            await work(self)
        }
    }

    // MARK: - Event Handling

    /// Takes in what `event` says about the node. Called in event order, ahead of the event's own task, so the latest
    /// position of a chat is the one kept.
    func receiveReadStateEvent(_ event: XMPPEvent, accountID: UUID) {
        guard syncsReadState else { return }
        if case .connected = event {
            nodes[accountID] = NodeState()
        } else if case let .pepItemsPublished(from, node, items) = event, node == XMPPNamespaces.displayedSynchronization {
            // Only the account itself says what its user has read.
            guard from == accountService?.accounts.first(where: { $0.id == accountID })?.jid else { return }
            let positions = Self.positions(in: items)
            for position in positions {
                nodes[accountID, default: NodeState()].notifications[position.chat, default: 0] += 1
            }
            chatService?.setReadElsewhere(positions, accountID: accountID)
        }
    }

    /// Reads and publishes in tasks of its own, so a server that is slow to answer holds up no other service.
    func handleEvent(_ event: XMPPEvent, accountID: UUID) {
        guard syncsReadState else { return }
        switch event {
        case .connected:
            startTask { service in
                // The server notifies this device once it has its initial presence, so no position published after the
                // node was read is missed.
                await service.accountService?.connectedClient(for: accountID)?.awaitInitialPresenceSent()
                await service.readNode(accountID: accountID)
                await service.publishPositions(accountID: accountID)
            }
        case .streamResumed:
            // The server replays the notifications missed during the drop.
            startTask { service in
                if service.nodes[accountID]?.isRead != true {
                    await service.readNode(accountID: accountID)
                }
                await service.publishPositions(accountID: accountID)
            }
        case .disconnected, .authenticationFailed, .plainSignInRefused,
             .messageReceived, .presenceReceived, .iqReceived,
             .rosterUpdated,
             .presenceUpdated, .presenceSubscriptionRequest,
             .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .messageCarbonReceived, .messageCarbonSent,
             .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .deliveryReceiptReceived, .chatMarkerReceived,
             .messageCorrected, .messageRetracted, .messageReacted, .messageModerated, .messageError,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged, .roomSubjectChanged,
             .roomInviteReceived, .roomInviteBounced, .roomMessageReceived, .mucPrivateMessageReceived, .roomDestroyed,
             .mucSelfPingFailed, .roomJoinRefused,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived, .callSessionChanged,
             .pepItemsPublished, .pepItemsRetracted,
             .vcardAvatarHashReceived,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    // MARK: - Reading

    /// Reads the whole node, where the server keeps it private to the account, and hands on the positions no
    /// notification named since. A node that was never published to holds none.
    private func readNode(accountID: UUID) async {
        guard let nodeID = nodes[accountID]?.id, let client = accountService?.connectedClient(for: accountID),
              let pepModule = await client.module(ofType: PEPModule.self),
              await chatService?.featureSource.accountInfo(accountID: accountID)?.supportsPrivatePEPStorage == true else { return }
        let items: [PEPItem]
        do {
            items = try await pepModule.retrieveItems(node: XMPPNamespaces.displayedSynchronization)
        } catch let error as XMPPStanzaError where error.condition == .itemNotFound {
            items = []
        } catch {
            log.warning("Could not read how far chats were read on other devices")
            log.debug("Could not read how far chats were read on other devices: \(error.localizedDescription)")
            return
        }
        guard let node = nodes[accountID], node.id == nodeID else { return }
        chatService?.setReadElsewhere(Self.positions(in: items).filter { node.notifications[$0.chat] == nil }, accountID: accountID)
        nodes[accountID]?.isRead = true
    }

    private static func positions(in items: [PEPItem]) -> [DisplayedPosition] {
        items.compactMap { DisplayedPosition.parse(itemID: $0.id, payload: $0.payload) }
    }

    // MARK: - Publishing

    /// Publishes the position of each of the account's chats that was read further here than the server knows, such as
    /// while offline, once the node was read and catch-up ended.
    private func publishPositions(accountID: UUID) async {
        guard nodes[accountID]?.isRead == true, let chatService, chatService.hasCatchUpEnded(accountID: accountID) else { return }
        let conversations = await (try? chatService.store.fetchConversations(for: accountID)) ?? []
        for conversation in conversations where conversation.readPosition != nil {
            publishPosition(of: conversation.id, accountID: accountID)
        }
    }

    /// Publishes how far a chat was read, unless the server knows. One publish of a chat runs at a time, and the chat is
    /// asked again after it when it was read further meanwhile, so only the newest position follows.
    private func publishPosition(of conversationID: UUID, accountID: UUID) {
        guard syncsReadState, nodes[accountID]?.isRead == true else { return }
        guard publishing[conversationID] == nil else {
            publishing[conversationID] = true
            return
        }
        publishing[conversationID] = false
        startTask { service in
            repeat {
                service.publishing[conversationID] = false
                await service.publishPositionOnce(of: conversationID, accountID: accountID)
            } while service.publishing[conversationID] == true
            service.publishing[conversationID] = nil
        }
    }

    private func publishPositionOnce(of conversationID: UUID, accountID: UUID) async {
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self),
              let position = await chatService?.positionToPublish(for: conversationID),
              let node = nodes[accountID], node.isRead else { return }
        do {
            try await pepModule.publishItem(
                node: XMPPNamespaces.displayedSynchronization, itemID: position.chat.description, payload: position.toXMLElement(),
                options: DisplayedPosition.publishOptions
            )
        } catch {
            log.warning("Could not publish how far a chat was read")
            log.debug("Could not publish how far a chat was read: \(error.localizedDescription)")
            return
        }
        // Without a notification since, which would tell what the node holds now, it holds what was published.
        guard let current = nodes[accountID], current.id == node.id, current.notifications[position.chat] == node.notifications[position.chat] else { return }
        chatService?.setReadElsewhere([position], accountID: accountID)
    }
}
