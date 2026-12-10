import DuckoXMPP
import Foundation

public struct RosterMutation: Sendable {
    public struct Item: Sendable {
        public let jid: BareJID
        public let name: String?
        public let subscription: Contact.Subscription
        public let asksForSubscription: Bool
        public let isPreApproved: Bool
        public let groups: [String]
        public let isRemoval: Bool

        public init(_ item: RosterItem) {
            self.jid = item.jid
            self.name = item.name
            self.subscription = switch item.subscription {
            case .none, .remove: .none
            case .to: .to
            case .from: .from
            case .both: .both
            }
            self.asksForSubscription = item.ask
            self.isPreApproved = item.approved
            self.groups = item.groups
            self.isRemoval = item.subscription == .remove
        }

        /// A new contact reads as blocked when `blockedBareJIDs` holds its address. An existing contact keeps its flag,
        /// since a roster change never sets or clears it. The block list and its block and unblock pushes do.
        public func merging(into existing: Contact?, accountID: UUID, blockedBareJIDs: Set<BareJID>) -> Contact {
            var contact = existing ?? Contact(
                id: UUID(), accountID: accountID, jid: jid, subscription: subscription, groups: groups,
                isBlocked: blockedBareJIDs.contains(jid), createdAt: Date()
            )
            contact.name = name
            contact.subscription = subscription
            contact.ask = asksForSubscription ? "subscribe" : nil
            contact.isPreApproved = isPreApproved
            contact.groups = groups
            return contact
        }
    }

    public enum Contents: Sendable {
        case snapshot([Item])
        case delta(Item)
    }

    public let accountID: UUID
    public let contents: Contents
    public let version: String?
    /// The bare addresses on the account's block list. A contact the mutation adds is marked blocked when its address is
    /// among them.
    public let blockedBareJIDs: Set<BareJID>

    public init(accountID: UUID, contents: Contents, version: String?, blockedBareJIDs: Set<BareJID> = []) {
        self.accountID = accountID
        self.contents = contents
        self.version = version
        self.blockedBareJIDs = blockedBareJIDs
    }
}
