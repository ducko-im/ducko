import DuckoXMPP
import Foundation

public struct Contact: Sendable, Identifiable {
    public var id: UUID
    public var accountID: UUID
    public var jid: BareJID
    public var name: String?
    public var localAlias: String?
    public var subscription: Subscription
    public var ask: String?
    public var isPreApproved: Bool
    public var groups: [String]
    public var avatarHash: String?
    public var avatarData: Data?
    public var isBlocked: Bool
    public var lastSeen: Date?
    public var createdAt: Date

    public enum Subscription: String, Sendable {
        case none, to, from, both
    }

    /// The private alias, else the roster name, on one line. Nil when both are missing or blank.
    public var nameIfSet: String? {
        localAlias?.collapsedToOneLine ?? name?.collapsedToOneLine
    }

    public var displayName: String {
        nameIfSet ?? jid.description
    }

    public var isPendingSubscription: Bool {
        ask == "subscribe"
    }

    /// Whether the roster item holds exactly this server name and these groups, in any order. The private alias is
    /// not part of the roster item.
    func holds(name: String?, groups: [String]) -> Bool {
        self.name == name && Set(self.groups) == Set(groups)
    }

    public init(
        id: UUID,
        accountID: UUID,
        jid: BareJID,
        name: String? = nil,
        localAlias: String? = nil,
        subscription: Subscription,
        ask: String? = nil,
        isPreApproved: Bool = false,
        groups: [String],
        avatarHash: String? = nil,
        avatarData: Data? = nil,
        isBlocked: Bool,
        lastSeen: Date? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.accountID = accountID
        self.jid = jid
        self.name = name
        self.localAlias = localAlias
        self.subscription = subscription
        self.ask = ask
        self.isPreApproved = isPreApproved
        self.groups = groups
        self.avatarHash = avatarHash
        self.avatarData = avatarData
        self.isBlocked = isBlocked
        self.lastSeen = lastSeen
        self.createdAt = createdAt
    }
}
