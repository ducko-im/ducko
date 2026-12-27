import Testing
@testable import DuckoXMPP

struct CallMessageTests {
    /// The messages of XEP-0353's examples: the element in each and what it says.
    struct Example: CustomTestStringConvertible {
        let element: String
        let action: CallMessage.Action

        var testDescription: String {
            element
        }

        static let all = [
            Example(
                element: "<propose xmlns='urn:xmpp:jingle-message:0' id='call-1'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose>",
                action: .propose([.audio])
            ),
            Example(element: "<ringing xmlns='urn:xmpp:jingle-message:0' id='call-1'/>", action: .ringing),
            Example(element: "<proceed xmlns='urn:xmpp:jingle-message:0' id='call-1'/>", action: .proceed),
            ending("retract", "cancel", "Retracted", .retract(CallEndReason(.cancel, text: "Retracted"))),
            ending("reject", "busy", "Busy", .reject(CallEndReason(.busy, text: "Busy"))),
            ending("finish", "success", "Success", .finish(CallEndReason(.success, text: "Success"))),
            ending("retract", "expired", "Tie-Break", .retract(CallEndReason(.expired, text: "Tie-Break"), isTieBreak: true)),
            ending("reject", "expired", "Tie-Break", .reject(CallEndReason(.expired, text: "Tie-Break"), isTieBreak: true))
        ]

        private static func ending(_ name: String, _ condition: String, _ text: String, _ action: CallMessage.Action) -> Example {
            let reason = "<reason xmlns='urn:xmpp:jingle:1'><\(condition)/><text>\(text)</text></reason>"
            let tieBreak = text == "Tie-Break" ? "<tie-break/>" : ""
            return Example(element: "<\(name) xmlns='urn:xmpp:jingle-message:0' id='call-1'>\(reason)\(tieBreak)</\(name)>", action: action)
        }
    }

    private static let propose = Example.all[0].element

    private func message(_ children: String, type: String = "type='chat'") throws -> XMPPMessage {
        try XMPPMessage(element: stanza("<message from='romeo@montague.example/orchard' \(type)>\(children)<store xmlns='urn:xmpp:hints'/></message>"))
    }

    @Test(arguments: Example.all)
    func `reads and writes the specification's examples`(example: Example) throws {
        let received = try message(example.element)

        let sent = try CallMessage(id: "call-1", action: example.action)
            .message(to: #require(JID.parse("juliet@capulet.example")), stanzaID: "m1").element

        #expect(CallMessage(received) == CallMessage(id: "call-1", action: example.action))
        #expect(try stanza(sent.xmlString).children == received.element.children)
        #expect(sent.attributes == ["type": "chat", "to": "juliet@capulet.example", "id": "m1"])
    }

    @Test(arguments: [
        "<received xmlns='urn:xmpp:carbons:2'>MESSAGE</received>",
        "<sent xmlns='urn:xmpp:carbons:2'>MESSAGE</sent>",
        "<result xmlns='urn:xmpp:mam:2' id='a1'>MESSAGE</result>"
    ])
    func `a forwarded copy reads like the message itself`(wrapper: String) throws {
        let copy = "<forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' type='chat'>\(Self.propose)</message></forwarded>"
        let element = try stanza("<message>\(wrapper.replacing("MESSAGE", with: copy))</message>")
        guard case let .element(wrapperElement)? = element.children.first else { throw XMPPClientError.unexpectedStreamState("No wrapper") }

        let forwarded = try #require(wrapperElement.child(named: "forwarded").flatMap(ForwardedMessage.parse))

        #expect(try CallMessage(forwarded.message) == CallMessage(message(Self.propose)))
    }

    /// A server returns a message it cannot deliver with its content, so a bounced proposal would look like a call.
    @Test(arguments: ["type='error'", "type='groupchat'", "type='normal'", "type='headline'", ""])
    func `only a chat message counts`(type: String) throws {
        #expect(try CallMessage(message(Self.propose, type: type)) == nil)
    }

    @Test(arguments: [
        "<encrypted xmlns='urn:xmpp:omemo:2'/>",
        "<encrypted xmlns='eu.siacs.conversations.axolotl'/>",
        "<encryption xmlns='urn:xmpp:eme:0' namespace='urn:xmpp:openpgp:0'/>"
    ])
    func `a call message next to an encrypted payload does not count`(payload: String) throws {
        #expect(try CallMessage(message(Self.propose + payload)) == nil)
    }

    @Test func `a proposal lists each kind of media once and leaves out unknown ones`() throws {
        let descriptions = ["video", "audio", "text", "video"].map { "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='\($0)'/>" }.joined()

        let call = try CallMessage(message("<propose xmlns='urn:xmpp:jingle-message:0' id='call-1'>\(descriptions)</propose>"))

        #expect(call?.action == .propose([.audio, .video]))
    }

    @Test(arguments: [
        "<propose xmlns='urn:xmpp:jingle-message:0' id='call-1'/>",
        "<propose xmlns='urn:xmpp:jingle-message:0' id='call-1'><description xmlns='urn:xmpp:jingle:apps:file-transfer:5' media='audio'/></propose>",
        "<ringing xmlns='urn:xmpp:jingle-message:0'/>",
        "<ringing xmlns='urn:xmpp:jingle-message:0' id=''/>",
        "<ringing xmlns='urn:xmpp:jingle-message:0' id='\(String(repeating: "x", count: 257))'/>",
        "<ringing xmlns='urn:xmpp:example' id='call-1'/>",
        "<hold xmlns='urn:xmpp:jingle-message:0' id='call-1'/>"
    ])
    func `an element that names no call is ignored`(element: String) throws {
        #expect(try CallMessage(message(element)) == nil)
    }

    @Test(arguments: CallEndReason.Condition.allCases)
    func `every reason of a Jingle session survives being sent`(condition: CallEndReason.Condition) throws {
        let reason = CallEndReason(condition)

        let received = try CallFixtures.received([reason.element])

        #expect(CallEndReason(in: received) == reason)
    }

    @Test(arguments: [
        "<reason><busy/></reason>",
        "<reason xmlns='urn:xmpp:jingle:1'><unheard-of/></reason>",
        "<reason xmlns='urn:xmpp:jingle:1'><busy xmlns='urn:xmpp:example'/></reason>"
    ])
    func `an ending with a reason this side does not know still ends the call`(reason: String) throws {
        let call = try CallMessage(message("<reject xmlns='urn:xmpp:jingle-message:0' id='call-1'>\(reason)</reject>"))

        #expect(call?.action == .reject(nil))
    }
}
