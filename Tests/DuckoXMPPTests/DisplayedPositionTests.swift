import Testing
@testable import DuckoXMPP

/// How the private node of read positions names a chat and its message (XEP-0490).
struct DisplayedPositionTests {
    private static let stanzaID = "<stanza-id xmlns='urn:xmpp:sid:0' id='S1' by='alice@example.com'/>"

    @Test(arguments: ["bob@example.com", "room@conference.example.com/carol"])
    func `a position reads back as it was built`(itemID: String) throws {
        let position = try DisplayedPosition(
            chat: #require(JID.parse(itemID)), stanzaID: "S1", assignedBy: #require(BareJID.parse("alice@example.com"))
        )

        #expect(DisplayedPosition.parse(itemID: itemID, payload: position.toXMLElement()) == position)
    }

    @Test(arguments: [
        "<displayed xmlns='urn:xmpp:mds:displayed:0'/>",
        "<displayed xmlns='urn:xmpp:mds:displayed:0'>\(stanzaID)\(stanzaID)</displayed>",
        "<displayed xmlns='urn:xmpp:mds:displayed:0'><stanza-id xmlns='urn:xmpp:sid:0' id='S1'/></displayed>",
        "<displayed xmlns='urn:xmpp:chat-markers:0'>\(stanzaID)</displayed>"
    ])
    func `a payload that does not name exactly one message is no position`(payload: String) throws {
        #expect(try DisplayedPosition.parse(itemID: "bob@example.com", payload: stanza(payload)) == nil)
    }
}
