/// How far the user read one chat, as their devices share it through Message Displayed Synchronization (XEP-0490).
public struct DisplayedPosition: Sendable, Equatable {
    /// The contact's or room's bare JID, or the occupant's address for a room's private chat.
    public let chat: JID
    /// The id of the newest message read, which `assignedBy`, the archive that holds the chat, gave it (XEP-0359).
    public let stanzaID: String
    public let assignedBy: BareJID

    public init(chat: JID, stanzaID: String, assignedBy: BareJID) {
        self.chat = chat
        self.stanzaID = stanzaID
        self.assignedBy = assignedBy
    }

    // MARK: - Parsing

    /// Parses a position from a PEP item, whose id is the chat's address. Nil unless the payload names exactly one
    /// message.
    public static func parse(itemID: String, payload: XMLElement) -> DisplayedPosition? {
        guard payload.name == "displayed", payload.namespace == XMPPNamespaces.displayedSynchronization, let chat = JID.parse(itemID) else {
            return nil
        }
        let stanzaIDs = payload.children(named: "stanza-id").filter { $0.namespace == XMPPNamespaces.stanzaID }
        guard stanzaIDs.count == 1, let stanzaID = stanzaIDs[0].attribute("id"),
              let assignedBy = stanzaIDs[0].attribute("by").flatMap(BareJID.parse) else { return nil }
        return DisplayedPosition(chat: chat, stanzaID: stanzaID, assignedBy: assignedBy)
    }

    // MARK: - Building

    /// Builds the `<displayed xmlns='urn:xmpp:mds:displayed:0'>` payload element.
    public func toXMLElement() -> XMLElement {
        var displayed = XMLElement(name: "displayed", namespace: XMPPNamespaces.displayedSynchronization)
        displayed.addChild(XMLElement(
            name: "stanza-id", namespace: XMPPNamespaces.stanzaID, attributes: ["id": stanzaID, "by": assignedBy.description]
        ))
        return displayed
    }

    // MARK: - Publish Options

    /// Publish options that keep the node private to the account and its items persistent, one per chat.
    public static let publishOptions = Bookmark.publishOptions
}
