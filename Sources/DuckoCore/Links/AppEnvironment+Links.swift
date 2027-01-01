import DuckoXMPP
import Foundation

public extension AppEnvironment {
    /// What `link` opens, and with which enabled account, or nil when no account is enabled. `accountID` is the account the
    /// link was clicked in, or nil where there is none, as for a link from another app. It only reads what Ducko has stored
    /// or loaded, so nobody learns of the click.
    func destination(of link: XMPPLink, clickedIn accountID: UUID?) async -> XMPPLinkDestination? {
        let candidates = await linkCandidates(for: link.jid, clickedIn: accountID)
        guard let first = candidates.first else { return nil }
        let fallback = candidates.count == 1 || first.accountID == accountID ? first : nil

        switch link.action {
        case let .join(password):
            if let joined = candidates.first(where: \.isInRoom) {
                return .chat(address: link.address, accountID: joined.accountID, draft: nil)
            }
            let match = candidates.first { $0.room != nil } ?? candidates.first { $0.bookmark != nil }
            return joinRoom(link.address, password: password, with: match ?? fallback, draft: nil)
        case let .addContact(name, group):
            if let match = candidates.first(where: \.isContact) {
                return .chat(address: link.address, accountID: match.accountID, draft: nil)
            }
            let match = candidates.first(where: \.hasDirectChat) ?? fallback
            return .addContact(address: link.address, name: name, group: group, accountID: match?.accountID)
        case let .message(body):
            return conversation(at: link.address, among: candidates, fallback: fallback, draft: body)
        case .none:
            return conversation(at: link.address, among: candidates, fallback: fallback, draft: nil)
        }
    }

    private func conversation(
        at address: String, among candidates: [LinkCandidate], fallback: LinkCandidate?, draft: RedactedText?
    ) -> XMPPLinkDestination {
        if let match = candidates.first(where: \.isContact) ?? candidates.first(where: { $0.hasDirectChat || $0.room != nil }) {
            return .chat(address: address, accountID: match.accountID, draft: draft)
        }
        // Opening a chat would store a person's chat at the room's address.
        if let match = candidates.first(where: { $0.bookmark != nil }) {
            return joinRoom(address, password: nil, with: match, draft: draft)
        }
        if candidates.contains(where: \.knowsRoomService) {
            return joinRoom(address, password: nil, with: fallback, draft: draft)
        }
        guard let fallback else { return .newChat(address: address, draft: draft) }
        return .chat(address: address, accountID: fallback.accountID, draft: draft)
    }

    private func joinRoom(
        _ address: String, password: RedactedText?, with candidate: LinkCandidate?, draft: RedactedText?
    ) -> XMPPLinkDestination {
        .joinRoom(
            address: address, nickname: candidate?.room?.roomNickname ?? candidate?.bookmark?.nickname, password: password,
            accountID: candidate?.accountID, draft: draft
        )
    }

    /// The enabled accounts with what each knows about `address`, the one with `accountID` first.
    private func linkCandidates(for address: BareJID, clickedIn accountID: UUID?) async -> [LinkCandidate] {
        // Read from the store, because the services load their own copies only once the contact list shows.
        var stored: [UUID: (conversations: [Conversation], contacts: [Contact])] = [:]
        for account in accountService.enabledAccounts {
            stored[account.id] = await (
                conversations: (try? store.fetchConversations(for: account.id)) ?? [],
                contacts: (try? store.fetchContacts(for: account.id)) ?? []
            )
        }
        // An account can be disabled, removed, or enabled during the reads.
        let enabledIDs = accountService.enabledAccounts.map(\.id)
        let orderedIDs = enabledIDs.filter { $0 == accountID } + enabledIDs.filter { $0 != accountID }
        return orderedIDs.map { id in
            linkCandidate(for: address, accountID: id, conversations: stored[id]?.conversations ?? [], contacts: stored[id]?.contacts ?? [])
        }
    }

    private func linkCandidate(
        for address: BareJID, accountID: UUID, conversations: [Conversation], contacts: [Contact]
    ) -> LinkCandidate {
        let bookmarks = bookmarksService.bookmarks(accountID: accountID)
        let bookmark = bookmarks.first { BareJID.parse($0.jidString) == address }
        let room = conversations.room(with: address, accountID: accountID)
        // A private chat with a room's occupant is stored under the room's address.
        let knowsRoomService = conversations.contains { !$0.isDirectChat && $0.jid.domainPart == address.domainPart }
            || bookmarks.contains { BareJID.parse($0.jidString)?.domainPart == address.domainPart }
        return LinkCandidate(
            accountID: accountID,
            isContact: contacts.contains { $0.jid == address },
            hasDirectChat: conversations.directChat(with: address, accountID: accountID) != nil,
            room: room,
            isInRoom: room.map { isInOrRejoins($0, bookmark: bookmark, accountID: accountID) } ?? false,
            bookmark: bookmark,
            knowsRoomService: knowsRoomService
        )
    }

    /// Whether the user is in `room`, is joining it, or will be back in it without doing anything.
    private func isInOrRejoins(_ room: Conversation, bookmark: RoomBookmark?, accountID: UUID) -> Bool {
        switch chatService.roomMembership(forRoomJIDString: room.jid.description, accountID: accountID) {
        case .joined, .joining:
            true
        case nil, .notJoined:
            room.roomDestruction == nil && (room.rejoinsOnConnect || bookmark?.autojoin == true)
        case .removed, .destroyed, .refused:
            false
        }
    }
}

/// What an enabled account knows about a link's address.
private struct LinkCandidate {
    let accountID: UUID
    let isContact: Bool
    let hasDirectChat: Bool
    let room: Conversation?
    /// In `room` now, or about to be back in it.
    let isInRoom: Bool
    let bookmark: RoomBookmark?
    /// Whether the account has a room on the address's domain stored or bookmarked, or a private chat in one.
    let knowsRoomService: Bool
}
