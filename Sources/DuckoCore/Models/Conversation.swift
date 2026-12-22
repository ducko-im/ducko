import DuckoXMPP
import Foundation

public struct Conversation: Sendable, Identifiable {
    public var id: UUID
    public var accountID: UUID?
    public var importSourceJID: String?
    public var jid: BareJID
    public var type: ConversationType
    public var displayName: String?
    /// Where the conversation sits among the pinned ones, lowest first, or nil when it is not pinned.
    public var pinPosition: Int?
    public var isMuted: Bool
    public var lastMessageDate: Date?
    public var lastMessagePreview: String?
    public var unreadCount: Int
    public var roomSubject: String?
    public var roomNickname: String?
    /// The occupant id the room gave the user's own presence when it last confirmed a join (XEP-0421).
    public var roomOccupantID: String?
    /// The user is in this room, so it is joined again on connect until they leave or are removed.
    public var rejoinsOnConnect: Bool
    /// Whether the room shows in the contact list. A room only visited, or removed from the list, keeps its history
    /// without a row.
    public var isListed: Bool
    public var encryptionEnabled: Bool
    /// The user switched encryption off in this chat, so a contact's encrypted message does not switch it back on.
    public var encryptionOptedOut: Bool
    /// The contact's latest request for unencrypted messages, whether or not the user has answered it.
    public var plaintextRequest: PlaintextRequest?
    public var occupantNickname: String?
    public var lastReadTimestamp: Date?
    public var createdAt: Date

    public enum ConversationType: String, Sendable {
        case chat, groupchat
    }

    public init(
        id: UUID,
        accountID: UUID? = nil,
        importSourceJID: String? = nil,
        jid: BareJID,
        type: ConversationType,
        displayName: String? = nil,
        pinPosition: Int? = nil,
        isMuted: Bool,
        lastMessageDate: Date? = nil,
        lastMessagePreview: String? = nil,
        unreadCount: Int,
        roomSubject: String? = nil,
        roomNickname: String? = nil,
        roomOccupantID: String? = nil,
        rejoinsOnConnect: Bool = false,
        isListed: Bool = true,
        encryptionEnabled: Bool = false,
        encryptionOptedOut: Bool = false,
        plaintextRequest: PlaintextRequest? = nil,
        occupantNickname: String? = nil,
        lastReadTimestamp: Date? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.accountID = accountID
        self.importSourceJID = importSourceJID
        self.jid = jid
        self.type = type
        self.displayName = displayName
        self.pinPosition = pinPosition
        self.isMuted = isMuted
        self.lastMessageDate = lastMessageDate
        self.lastMessagePreview = lastMessagePreview
        self.unreadCount = unreadCount
        self.roomSubject = roomSubject
        self.roomNickname = roomNickname
        self.roomOccupantID = roomOccupantID
        self.rejoinsOnConnect = rejoinsOnConnect
        self.isListed = isListed
        self.encryptionEnabled = encryptionEnabled
        self.encryptionOptedOut = encryptionOptedOut
        self.plaintextRequest = plaintextRequest
        self.occupantNickname = occupantNickname
        self.lastReadTimestamp = lastReadTimestamp
        self.createdAt = createdAt
    }

    public var isPinned: Bool {
        pinPosition != nil
    }

    public var pinSlot: PinSlot? {
        pinPosition.map { PinSlot(position: $0, conversationID: id) }
    }

    /// A chat with one contact: not a room, and not a private chat with a room's occupant.
    public var isDirectChat: Bool {
        type == .chat && occupantNickname == nil
    }

    /// A room with a row in the contact list.
    public var isListedRoom: Bool {
        type == .groupchat && isListed
    }

    /// The unread messages a badge counts: none while the chat is muted.
    public var badgedUnreadCount: Int {
        isMuted ? 0 : unreadCount
    }

    /// The contact's request for unencrypted messages while it waits for the user's answer: encryption is on and the
    /// request is not confirmed.
    public var unansweredPlaintextRequest: PlaintextRequest? {
        guard encryptionEnabled, let plaintextRequest, !plaintextRequest.isConfirmed else { return nil }
        return plaintextRequest
    }

    /// Whether the server archive can be asked for this conversation's history. An archive query names a bare address,
    /// which cannot single out one occupant of a room.
    public var hasArchivedHistory: Bool {
        occupantNickname == nil
    }

    /// The address that opens this conversation: `room@service/nickname` for a private chat with a room's occupant, else
    /// the bare address.
    public var chatAddress: JID {
        occupantNickname.flatMap { FullJID(bareJID: jid, resourcePart: $0) }.map(JID.full) ?? .bare(jid)
    }

    /// Non-empty title on one line: the stored name, else the local part of a room's JID or the nickname of a room's
    /// occupant, else the bare JID. A direct chat's title leaves out the contact's name, which `title(with:)` puts first.
    public var displayTitle: String {
        if let name = displayName?.collapsedToOneLine { return name }
        let fallback = switch type {
        case .groupchat: jid.localPart
        case .chat: occupantNickname?.collapsedToOneLine
        }
        return fallback ?? jid.description
    }

    /// The name this conversation is shown under: in a direct chat the contact's name if set, else `displayTitle`.
    /// `contact` is the one at its address, which can also be a room's. A room and a room's private chat keep their own
    /// title.
    public func title(with contact: Contact?) -> String {
        guard isDirectChat else { return displayTitle }
        return contact?.nameIfSet ?? displayTitle
    }

    /// Makes `message` the last message unless the one stored is newer. Dates compare to the second, the precision
    /// transcripts keep, so a message read back from a transcript ties with itself as it was received. `winsTies`
    /// settles such a tie.
    mutating func recordLastMessage(_ message: ChatMessage, winsTies: Bool) {
        let seconds = { (date: Date) in date.timeIntervalSince1970.rounded(.down) }
        if let stored = lastMessageDate.map(seconds) {
            let date = seconds(message.timestamp)
            guard winsTies ? date >= stored : date > stored else { return }
        }
        lastMessageDate = message.timestamp
        lastMessagePreview = String(message.previewText.prefix(100))
    }
}

public extension [Conversation] {
    /// The unread messages the Dock badge counts: those of chats listed in the app, none from a muted one.
    var badgedUnreadTotal: Int {
        filter(\.isListed).reduce(0) { $0 + $1.badgedUnreadCount }
    }

    /// The account's chat with `jid` alone. A room or a room's private chat at the same address is never it.
    func directChat(with jid: BareJID, accountID: UUID) -> Conversation? {
        first { $0.isDirectChat && $0.jid == jid && $0.accountID == accountID }
    }

    /// The account's room with `jid`. A chat with a contact at the same address or with one of the room's occupants is
    /// never it.
    func room(with jid: BareJID, accountID: UUID) -> Conversation? {
        first { $0.type == .groupchat && $0.jid == jid && $0.accountID == accountID }
    }
}
