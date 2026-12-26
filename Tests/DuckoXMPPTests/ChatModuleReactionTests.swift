import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoXMPP

// MARK: - Helpers

/// One `.messageReacted` event as a contact's stanza produced it.
private struct Reported: Equatable {
    let targetID: String
    let emojis: [String]
    let from: String?
}

/// What `ChatModule` reports of a contact's message with `children`. Every event but a reaction is an issue.
private func reported(from message: XMPPMessage) throws -> [Reported] {
    let recorded = OSAllocatedUnfairLock<[XMPPEvent]>(initialState: [])
    let module = ChatModule()
    module.setUp(makeStubModuleContext(emitEvent: { event in recorded.withLock { $0.append(event) } }))

    try module.handleMessage(message)

    return try recorded.withLock { $0 }.map { event in
        guard case let .messageReacted(targetID, emojis, message, nil) = event else {
            throw XMPPClientError.unexpectedStreamState("Expected messageReacted")
        }
        return Reported(targetID: targetID, emojis: emojis, from: message.from?.description)
    }
}

private func message(_ children: String) throws -> XMPPMessage {
    try XMPPMessage(element: stanza("<message from='contact@example.com/res' to='user@example.com/ducko' type='chat' id='r-1'>\(children)</message>"))
}

private let thumbsUp = "<reactions xmlns='urn:xmpp:reactions:0' id='m-1'><reaction>👍</reaction></reactions>"

// MARK: - Tests

enum ChatModuleReactionTests {
    struct IncomingReaction {
        @Test(arguments: [
            ("<reactions xmlns='urn:xmpp:reactions:0' id='m-1'><reaction>👋</reaction><reaction>🐢</reaction></reactions>", ["👋", "🐢"]),
            ("<reactions xmlns='urn:xmpp:reactions:0' id='m-1'/>", []),
            (
                "<reactions xmlns='urn:xmpp:reactions:0' id='m-1'><reaction>👋</reaction><reaction>🐢</reaction><reaction>👋</reaction></reactions>",
                ["👋", "🐢"]
            )
        ] as [(String, [String])])
        func `A contact's set of reactions is reported whole, empty when they removed them, and each emoji once`(
            reactions: String, emojis: [String]
        ) throws {
            let events = try reported(from: message(reactions))

            #expect(events == [Reported(targetID: "m-1", emojis: emojis, from: "contact@example.com/res")])
        }

        @Test func `Reactions that name no message are dropped, and are not a message either`() throws {
            let received = try message("<reactions xmlns='urn:xmpp:reactions:0'><reaction>👍</reaction></reactions>")

            #expect(try reported(from: received).isEmpty)
            #expect(received.hasClassifiedEvent)
        }

        /// The children next to an encrypted payload are outside the encryption (XEP-0420).
        @Test(arguments: [
            "<encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>AAAA</payload></encrypted>",
            "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'/><payload>AAAA</payload></encrypted>",
            "<encryption xmlns='urn:xmpp:eme:0' namespace='urn:xmpp:openpgp:0'/>"
        ])
        func `Reactions in the clear next to an encrypted payload are not reported`(encryption: String) throws {
            #expect(try reported(from: message(thumbsUp + encryption)).isEmpty)
        }
    }

    struct FallbackBody {
        @Test(arguments: [
            "<body>👍</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'/>",
            "<body>👍</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'><body/></fallback>",
            "<body>👍 yes</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'><body start='0' end='5'/></fallback>",
            "<body xml:lang='en'>Liked</body><body xml:lang='de'>Mag ich</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'/>"
        ])
        func `Reactions whose body is their fallback as a whole are reported, never shown as a message`(body: String) throws {
            let received = try message(thumbsUp + body)

            #expect(try reported(from: received).map(\.emojis) == [["👍"]])
            #expect(received.hasClassifiedEvent)
        }

        @Test(arguments: [
            "<body>👍</body>",
            "<body>👍 yes</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'><body start='0' end='1'/></fallback>",
            "<body>👍 yes</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'><body start='1' end='5'/></fallback>",
            "<body>👍</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reply:0'/>",
            "<body>👍</body><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'><subject/></fallback>",
            """
            <body xml:lang='en'>Liked</body><body xml:lang='de'>Mag ich</body>\
            <fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reactions:0'><body start='0' end='5'/></fallback>
            """
        ])
        func `A message with a body beyond the fallback stays a message, and its reactions are ignored`(body: String) throws {
            let received = try message(thumbsUp + body)

            #expect(try reported(from: received).isEmpty)
            #expect(!received.hasClassifiedEvent)
        }
    }

    struct ReactionFeature {
        @Test func `The chat module declares the reactions feature`() {
            #expect(ChatModule().features.contains("urn:xmpp:reactions:0"))
        }
    }
}
