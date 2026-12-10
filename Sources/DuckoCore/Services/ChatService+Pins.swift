import DuckoXMPP
import Foundation

public extension ChatService {
    /// Pins the conversation below every pinned conversation of every account, or unpins it. Pinning one already
    /// pinned keeps its place.
    func setPinned(_ pinned: Bool, conversationID: UUID, accountID: UUID) async throws {
        guard pinned else {
            try await mutateConversation(conversationID, accountID: accountID) { $0.pinPosition = nil }
            return
        }
        let nextPosition = try await (store.fetchAllConversations().compactMap(\.pinPosition).max() ?? -1) + 1
        try await mutateConversation(conversationID, accountID: accountID) {
            if $0.pinPosition == nil { $0.pinPosition = nextPosition }
        }
    }

    func setMuted(_ muted: Bool, conversationID: UUID, accountID: UUID) async throws {
        try await mutateConversation(conversationID, accountID: accountID) { $0.isMuted = muted }
    }

    /// Every account's pinned conversations as stored, loaded or not, in pin order.
    func pinnedConversations() async throws -> [Conversation] {
        try await store.fetchAllConversations()
            .compactMap { conversation in conversation.pinSlot.map { (slot: $0, conversation: conversation) } }
            .sorted { $0.slot < $1.slot }
            .map(\.conversation)
    }

    /// Puts the pinned conversations `visibleOrder` names in that order, among the places they hold now. Every other
    /// pin keeps its place: one the caller does not show, such as another account's or a room removed from the list,
    /// and one the caller's view missed. Ids of conversations that are not pinned are ignored.
    func reorderPinned(visibleOrder: [UUID]) async throws {
        var pins = try await pinnedConversations()
        let pinnedIDs = Set(pins.map(\.id))
        var requested: [UUID] = []
        for id in visibleOrder where pinnedIDs.contains(id) && !requested.contains(id) {
            requested.append(id)
        }
        let places = pins.indices.filter { requested.contains(pins[$0].id) }
        guard places.map({ pins[$0].id }) != requested else { return }
        let byID = Dictionary(uniqueKeysWithValues: pins.map { ($0.id, $0) })
        for (place, id) in zip(places, requested) {
            if let conversation = byID[id] { pins[place] = conversation }
        }

        var changedAccounts: Set<UUID> = []
        for (position, conversation) in pins.enumerated() where conversation.pinPosition != position {
            // A pin removed since the read above stays removed.
            try await store.updateConversation(conversation.id) {
                if $0.pinPosition != nil { $0.pinPosition = position }
            }
            if let accountID = conversation.accountID { changedAccounts.insert(accountID) }
        }
        for accountID in changedAccounts where conversationsByAccount[accountID] != nil {
            try await setConversations(store.fetchConversations(for: accountID), for: accountID)
        }
    }

    /// The account's chat with the contact `jidString` alone, created when there is none, and published.
    func openDirectConversation(jidString: String, accountID: UUID) async throws -> Conversation {
        guard let jid = BareJID.parse(jidString) else {
            throw ChatServiceError.invalidJID(jidString)
        }
        let conversation = try await findOrCreateDirectConversation(for: jid, accountID: accountID)
        try await setConversations(store.fetchConversations(for: accountID), for: accountID)
        return conversation
    }
}
