import DuckoTestSupport
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoXMPP

// MARK: - Helpers

private let testRoomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// A room that advertises occupant ids, joined as `me`, with `alice` present. The room and chat modules it drives
/// record their events in one list and the stanzas they send in another.
private struct ReactionRoom {
    let muc: MUCModule
    let chat: ChatModule
    private let recorded: OSAllocatedUnfairLock<[XMPPEvent]>
    private let sent: OSAllocatedUnfairLock<[XMLElement]>

    init() async throws {
        let recorded = OSAllocatedUnfairLock<[XMPPEvent]>(initialState: [])
        let sent = OSAllocatedUnfairLock<[XMLElement]>(initialState: [])
        self.recorded = recorded
        self.sent = sent
        let context = makeStubModuleContext(
            sendStanza: { stanza, onAccepted in
                sent.withLock { $0.append(stanza.element) }
                onAccepted?()
            },
            sendIQ: { iq, _ in
                iq.childElement?.namespace == XMPPNamespaces.discoInfo ? discoInfoQuery(features: [XMPPNamespaces.occupantID]) : nil
            },
            emitEvent: { event in recorded.withLock { $0.append(event) } }
        )
        self.muc = MUCModule()
        self.chat = ChatModule(mucModule: muc)
        muc.setUp(context)
        chat.setUp(context)
        try await muc.joinRoom(testRoomJID, nickname: "me")
        try receivePresence(from: "me", occupantID: "own-id", extra: "<status code='110'/>")
        try receivePresence(from: "alice", occupantID: "alice-id")
        recorded.withLock { $0 = [] }
        sent.withLock { $0 = [] }
    }

    private func receivePresence(from nickname: String, occupantID: String, extra: String = "") throws {
        try muc.handlePresence(XMPPPresence(element: stanza("""
        <presence from='\(testRoomJID)/\(nickname)'>\
        <x xmlns='\(XMPPNamespaces.mucUser)'><item affiliation='member' role='participant'/>\(extra)</x>\
        <occupant-id xmlns='\(XMPPNamespaces.occupantID)' id='\(occupantID)'/></presence>
        """)))
    }

    /// Gives a message from `alice` with `children` to both modules, as the client does, and returns what they reported.
    func receive(type: String, _ children: String) throws -> [XMPPEvent] {
        let message = try XMPPMessage(element: stanza("""
        <message type='\(type)' from='\(testRoomJID)/alice' id='r-1'>\(children)\
        <occupant-id xmlns='\(XMPPNamespaces.occupantID)' id='alice-id'/></message>
        """))
        try chat.handleMessage(message)
        try muc.handleMessage(message)
        return recorded.withLock { $0 }
    }

    var sentMessages: [XMPPMessage] {
        sent.withLock { $0 }.map(XMPPMessage.init)
    }
}

/// `events` in short: a reaction's target, emoji, message type and author, and a message's id.
private func summaries(of events: [XMPPEvent]) -> [String] {
    events.map { event in
        switch event {
        case let .messageReacted(targetID, emojis, message, roomAuthor):
            "\(message.messageType?.rawValue ?? "") \(targetID) \(emojis.joined()) by \(roomAuthor?.occupantID ?? "nobody")"
        case let .roomMessageReceived(message, _), let .mucPrivateMessageReceived(message, _): "message \(message.id ?? "")"
        default: "other"
        }
    }
}

private let thumbsUp = "<reactions xmlns='urn:xmpp:reactions:0' id='s-1'><reaction>👍</reaction></reactions>"

// MARK: - Tests

enum MUCModuleReactionTests {
    struct IncomingReaction {
        @Test(arguments: [
            (thumbsUp, "groupchat s-1 👍 by alice-id"),
            ("<reactions xmlns='urn:xmpp:reactions:0' id='s-1'/>", "groupchat s-1  by alice-id"),
            (
                "<reactions xmlns='urn:xmpp:reactions:0' id='s-1'><reaction>👋</reaction><reaction>🐢</reaction><reaction>👋</reaction></reactions>",
                "groupchat s-1 👋🐢 by alice-id"
            ),
            (thumbsUp + "<body>👍</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'/>", "groupchat s-1 👍 by alice-id")
        ])
        func `An occupant's set of reactions is reported with who sent it, never as a room message`(children: String, expected: String) async throws {
            let room = try await ReactionRoom()

            #expect(try summaries(of: room.receive(type: "groupchat", children)) == [expected])
        }

        @Test func `Reactions that name no message are dropped`() async throws {
            let room = try await ReactionRoom()

            #expect(try room.receive(type: "groupchat", "<reactions xmlns='urn:xmpp:reactions:0'><reaction>👍</reaction></reactions>").isEmpty)
        }

        @Test(arguments: [
            "<body>👍</body>",
            "<body>👍 yes</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'><body start='0' end='1'/></fallback>"
        ])
        func `A room message with a body beyond the fallback stays a message`(body: String) async throws {
            let room = try await ReactionRoom()

            #expect(try summaries(of: room.receive(type: "groupchat", thumbsUp + body)) == ["message r-1"])
        }

        /// The children next to an encrypted payload are outside the encryption (XEP-0420). `OMEMOModule` reports the
        /// OMEMO one, and the other shows its notice.
        @Test(arguments: [
            ("<encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>AAAA</payload></encrypted>", []),
            ("<encryption xmlns='urn:xmpp:eme:0' namespace='urn:xmpp:openpgp:0'/>", ["message r-1"])
        ] as [(String, [String])])
        func `Reactions in the clear next to an encrypted payload are not reported`(encryption: String, expected: [String]) async throws {
            let room = try await ReactionRoom()

            #expect(try summaries(of: room.receive(type: "groupchat", thumbsUp + encryption)) == expected)
        }
    }

    struct PrivateChat {
        @Test(arguments: ["", "<body>👍</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'/>"])
        func `An occupant's private reaction is reported once with who sent it, and is not a private message`(body: String) async throws {
            let room = try await ReactionRoom()

            #expect(try summaries(of: room.receive(type: "chat", thumbsUp + body)) == ["chat s-1 👍 by alice-id"])
        }

        @Test(arguments: [["👋", "🐢"], []])
        func `A private message without a body carries the reactions and no body element`(emojis: [String]) async throws {
            let room = try await ReactionRoom()
            let reactions = MessageReactions(to: "pm-1", emojis: emojis)

            try await room.muc.sendPrivateMessage(to: testRoomJID, nickname: "alice", body: nil, additionalElements: [reactions.element])

            let sent = try #require(room.sentMessages.first)
            #expect(room.sentMessages.count == 1)
            #expect(sent.to?.description == "room@conference.example.com/alice")
            #expect(sent.element.child(named: "body") == nil)
            #expect(sent.reactions == reactions)
        }
    }
}
