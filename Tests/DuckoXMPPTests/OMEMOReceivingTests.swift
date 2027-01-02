import DuckoTestSupport
import Testing
@testable import DuckoXMPP

/// Reading OMEMO messages: the envelope's affixes, room senders, what goes to the modules that act in the clear, and
/// the empty messages a device owes its peers.
struct OMEMOReceivingTests {
    private let parties: Parties

    init() async throws {
        self.parties = try await Parties.make()
    }

    @Test func `a message reads as its envelope's content with the stanza's attributes and the envelope's time`() async throws {
        let message = try await parties.aliceSends([bodyElement("hi")], id: "m1")

        try parties.bob.handleMessage(message)

        let decrypted = try #require(parties.bobRecorder.decryptedEvents.first)
        #expect(decrypted.message.body == "hi")
        #expect(decrypted.message.id == "m1")
        #expect(decrypted.message.from == message.from)
        #expect(decrypted.sentTime == testEnvelopeTime)
    }

    /// The second message repeats the key exchange of the session it is read through.
    @Test func `a decrypted message names the key of its sender, from a key exchange and through the session it built`() async throws {
        for id in ["m1", "m2"] {
            try await parties.bob.handleMessage(parties.aliceSends([bodyElement(id)], id: id))
        }

        let key = try #require(parties.alice.ownDevice?.fingerprint)
        #expect(parties.bobRecorder.decryptedEvents.map(\.senderFingerprint) == [key, key])
    }

    /// The envelope names who wrote it and to whom (XEP-0420), so a stanza readdressed on the way is not believed.
    @Test(arguments: [("alice@example.org/phone", "bob@example.org/desktop", true), ("mallory@example.org/x", "bob@example.org/desktop", false),
                      ("alice@example.org/phone", "carol@example.org/desktop", false)])
    func `the reference's envelope passes only in a stanza between the parties it names`(from: String, to: String, passes: Bool) throws {
        let fixture = try #require(try OMEMO2Fixtures.conversation().messages.first)
        let recorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("bob@example.org/desktop")))
        let bob = try recorder.installedModule(identity: OMEMO2Fixtures.device("bob").identityData)
        var message = XMLElement(name: "message", attributes: ["from": from, "to": to, "type": "chat", "id": "m0"])
        try message.addChild(stanza(fixture.encrypted))

        try bob.handleMessage(XMPPMessage(element: message))

        if passes {
            #expect(recorder.decryptedEvents.map(\.message.body) == ["Hello Bob!"])
        } else {
            #expect(recorder.outcomes.map(\.reason) == [.mismatchedEnvelope])
        }
    }

    /// XEP-0384 requires the recipient affix only in a room's envelope, and makes the sender affix a SHOULD.
    @Test(arguments: ["<from jid='alice@example.com'/>", ""])
    func `a chat message's envelope may leave out its recipient, and its sender`(fromAffix: String) async throws {
        let message = try await parties.aliceSends(envelope: envelope(body: "hi", affixes: fromAffix), id: "m1")

        try parties.bob.handleMessage(message)

        #expect(parties.bobRecorder.decryptedEvents.map(\.message.body) == ["hi"])
    }

    /// The recipient tells a room message from a private one, so a server cannot pass one off as the other (XEP-0384).
    @Test(arguments: [XMPPMessage.MessageType.groupchat, .chat])
    func `a room message or room's private message whose envelope names no recipient is reported`(type: XMPPMessage.MessageType) async throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        try await parties.bobJoins(room, aliceRevealed: true)

        let message = try await parties.aliceSends(
            envelope: envelope(body: "hi", affixes: "<from jid='alice@example.com'/>"), id: "m1", type: type, from: "\(room)/alice"
        )
        try parties.bob.handleMessage(message)

        #expect(parties.bobRecorder.outcomes.map(\.reason) == [.mismatchedEnvelope])
    }

    /// The decrypted message names that address and device, not the room, so its sender's trust can be looked up.
    @Test(arguments: [true, false])
    func `a room message decrypts with the session of the occupant's real address, which its envelope names`(revealsJIDs: Bool) async throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        try await parties.bobJoins(room, aliceRevealed: revealsJIDs)
        let encrypted = try await parties.alice.encryptGroupMessage(
            content: [bodyElement("hello room")], legacyBody: nil, time: testEnvelopeTime, roomJID: room, recipients: [(parties.bobJID, [200])], ownDeviceIDs: []
        ).omemo2
        var message = XMLElement(name: "message", attributes: ["from": "\(room)/alice", "to": "bob@example.com/laptop", "type": "groupchat", "id": "g1"])
        message.addChild(encrypted)

        try parties.bob.handleMessage(XMPPMessage(element: message))

        if revealsJIDs {
            #expect(parties.bobRecorder.decryptedEvents.map(\.message.body) == ["hello room"])
            #expect(parties.bobRecorder.decryptedEvents.first?.message.from?.description == "\(room)/alice")
            #expect(parties.bobRecorder.decryptedEvents.first?.senderJID == parties.aliceJID)
            #expect(parties.bobRecorder.decryptedEvents.first?.senderDeviceID == 100)
        } else {
            #expect(parties.bobRecorder.outcomes.map(\.reason) == [.senderHidden])
        }
    }

    /// The sender writes the envelope, and only the room can vouch for an occupant id.
    @Test func `a room message's occupant id is its outer stanza's, and one inside the envelope is dropped`() async throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        try await parties.bobJoins(room, aliceRevealed: true)
        // The room's disco#info as its join stored it.
        parties.mucModule.state.withLock { $0.knownRoomInfo[room] = .init(identities: [], features: [XMPPNamespaces.occupantID]) }
        let forged = XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "forged-id"])
        let encrypted = try await parties.alice.encryptGroupMessage(
            content: [bodyElement("hello room"), forged], legacyBody: nil, time: testEnvelopeTime, roomJID: room, recipients: [(parties.bobJID, [200])], ownDeviceIDs: []
        ).omemo2
        var message = XMLElement(name: "message", attributes: ["from": "\(room)/alice", "to": "bob@example.com/laptop", "type": "groupchat", "id": "g1"])
        message.addChild(encrypted)
        message.addChild(XMLElement(name: "occupant-id", namespace: XMPPNamespaces.occupantID, attributes: ["id": "alice-id"]))

        try parties.bob.handleMessage(XMPPMessage(element: message))

        let decrypted = try #require(parties.bobRecorder.decryptedEvents.first)
        #expect(decrypted.message.occupantID == nil)
        let roomAuthors = parties.bobRecorder.events.compactMap { event -> RoomAuthorIdentity? in
            if case let .omemoEncryptedMessageReceived(_, _, roomAuthor) = event { roomAuthor } else { nil }
        }
        #expect(roomAuthors.map(\.occupantID) == ["alice-id"])
    }

    /// XEP-0420 has the recipient discard the elements a server acts on, since inside the envelope the server never saw
    /// them.
    @Test func `processing hints, extended addressing and an encryption hint inside the envelope are dropped`() async throws {
        let message = try await parties.aliceSends([
            bodyElement("hi"),
            XMLElement(name: "encryption", namespace: XMPPNamespaces.eme, attributes: ["namespace": XMPPNamespaces.omemo]),
            XMLElement(name: "store", namespace: XMPPNamespaces.processingHints),
            XMLElement(name: "addresses", namespace: XMPPNamespaces.addresses)
        ], id: "m1")

        try parties.bob.handleMessage(message)

        let decrypted = try #require(parties.bobRecorder.decryptedEvents.first)
        #expect(decrypted.message.body == "hi")
        #expect(decrypted.message.element.child(named: "encryption", namespace: XMPPNamespaces.eme) == nil)
        #expect(decrypted.message.element.child(named: "store", namespace: XMPPNamespaces.processingHints) == nil)
        #expect(decrypted.message.element.child(named: "addresses", namespace: XMPPNamespaces.addresses) == nil)
    }

    /// A call message counts only in the clear, so the sender cannot place a call through a message this side shows.
    @Test func `a call message inside the envelope is dropped`() async throws {
        let bob = try #require(JID.parse("bob@example.com"))
        let proposal = CallMessage(id: "call-1", action: .propose([.audio])).message(to: bob, stanzaID: "m1")
        let element = try #require(proposal.element.child(named: "propose"))
        let message = try await parties.aliceSends([bodyElement("hi"), element], id: "m1")

        try parties.bob.handleMessage(message)

        let decrypted = try #require(parties.bobRecorder.decryptedEvents.first)
        #expect(decrypted.message.body == "hi")
        #expect(CallMessage(decrypted.message) == nil)
    }

    @Test func `a room's private message decrypts with the session of the occupant's real address`() async throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        try await parties.bobJoins(room, aliceRevealed: true)
        var message = try await parties.aliceSends([bodyElement("psst")], id: "p1")
        message.element.attributes["from"] = "\(room)/alice"

        try parties.bob.handleMessage(message)

        #expect(parties.bobRecorder.decryptedEvents.map(\.message.body) == ["psst"])
    }

    enum ArchivedRoomAuthor: CaseIterable {
        /// The archive names alice, who is no longer in the room.
        case departed
        /// The archive names alice, whose nickname now belongs to carol.
        case nicknameTaken
        /// The archive names no one.
        case unrecorded
    }

    /// The occupant list tells who holds a nickname now, which need not be who held it when the archive stored the entry.
    @Test(arguments: ArchivedRoomAuthor.allCases)
    func `an archived room message decrypts with the session of the real JID its archive records, never the live occupant's`(
        author: ArchivedRoomAuthor
    ) async throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        if author == .nicknameTaken {
            _ = try await parties.mucModule.joinRoom(room, nickname: "bob")
            try parties.mucModule.handlePresence(XMPPPresence(element: stanza(
                "<presence from='\(room)/alice'><x xmlns='\(XMPPNamespaces.mucUser)'><item affiliation='member' role='participant' jid='carol@example.com/x'/></x></presence>"
            )))
        }
        let encrypted = try await parties.alice.encryptGroupMessage(
            content: [bodyElement("hello room")], legacyBody: nil, time: testEnvelopeTime, roomJID: room, recipients: [(parties.bobJID, [200])], ownDeviceIDs: []
        ).omemo2
        var message = XMLElement(name: "message", attributes: ["from": "\(room)/alice", "to": "bob@example.com/laptop", "type": "groupchat", "id": "g1"])
        message.addChild(encrypted)

        let outcome = parties.bob.receiveArchivedMessage(
            XMPPMessage(element: message), sender: author == .unrecorded ? nil : parties.aliceJID, isRoomPrivateMessage: false, allowsKeyExchange: true
        )

        switch author {
        case .departed, .nicknameTaken:
            guard case let .decrypted(decrypted)? = outcome else {
                Issue.record("Expected a decrypted message, got \(String(describing: outcome))")
                return
            }
            #expect(decrypted.message.body == "hello room")
            #expect(decrypted.senderJID == parties.aliceJID)
        case .unrecorded:
            #expect(outcome?.reason == .senderHidden)
        }
    }

    /// An archived key exchange can be older than a session this connection built or took up live, and must not replace
    /// it. With no such session, catch-up takes it up.
    @Test(arguments: [true, false])
    func `an archived key exchange is taken up unless this connection built the device's session live`(bobStartedSession: Bool) async throws {
        if bobStartedSession {
            _ = try await parties.bob.encryptMessage(plaintext: "first", to: parties.aliceJID, recipientDeviceIDs: [100], ownDeviceIDs: [])
        }
        let message = try await parties.aliceSends([bodyElement("hi")], id: "m1")

        let outcome = parties.bob.receiveArchivedMessage(message, sender: nil, isRoomPrivateMessage: false, allowsKeyExchange: true)

        let body: String? = if case let .decrypted(decrypted)? = outcome { decrypted.message.body } else { nil }
        #expect(body == (bobStartedSession ? nil : "hi"))
    }

    /// Reading an archive again, or scrolling back past messages received live, meets the same copies. Older history takes
    /// up no key exchange, and a sender's first messages all repeat the session's.
    @Test(arguments: [true, false])
    func `an archived copy of a message read before is told apart, and a live one shows nothing`(allowsKeyExchange: Bool) async throws {
        let messages = try await [parties.aliceSends([bodyElement("one")], id: "m1"), parties.aliceSends([bodyElement("two")], id: "m2")]
        for message in messages {
            try parties.bob.handleMessage(message)
        }

        for message in messages {
            #expect(try isKeyExchange(#require(message.element.child(named: "encrypted"))))
            let outcome = parties.bob.receiveArchivedMessage(message, sender: nil, isRoomPrivateMessage: false, allowsKeyExchange: allowsKeyExchange)
            #expect(outcome?.isAlreadyRead == true)
            #expect(parties.bob.receiveForwardedMessage(message) == nil)
        }
    }

    @Test func `older history refuses a key exchange not read before`() async throws {
        let message = try await parties.aliceSends([bodyElement("one")], id: "m1")

        #expect(parties.bob.receiveArchivedMessage(message, sender: nil, isRoomPrivateMessage: false, allowsKeyExchange: false) == nil)
    }

    /// Its key belongs to the message read before, and what it carries does not.
    @Test func `a corrupt message that repeats the session's key exchange is not taken for a copy`() async throws {
        let message = try await parties.aliceSends([bodyElement("one")], id: "m1")
        try parties.bob.handleMessage(message)
        var corrupt = message
        var encrypted = try #require(message.element.child(named: "encrypted"))
        encrypted.children = encrypted.children.map { child in
            guard case let .element(element) = child, element.name == "payload" else { return child }
            var payload = XMLElement(name: "payload")
            payload.addText("AAAA")
            return .element(payload)
        }
        corrupt.element.children = [.element(encrypted)]

        let outcome = parties.bob.receiveArchivedMessage(corrupt, sender: nil, isRoomPrivateMessage: false, allowsKeyExchange: true)

        #expect(outcome?.isAlreadyRead != true)
    }

    /// Only what the encryption covers counts: a receipt, marker or chat state next to the payload could be anyone's.
    @Test func `a receipt request and chat state inside the envelope are acted on, and those next to the payload are not`() async throws {
        let receipts = ReceiptsModule()
        let chatStates = ChatStatesModule()
        receipts.setUp(parties.bobRecorder.context)
        chatStates.setUp(parties.bobRecorder.context)
        parties.bobRecorder.forwardDecryptedMessages(to: [receipts, chatStates])
        var message = try await parties.aliceSends(
            [bodyElement("hi"), XMLElement(name: "request", namespace: XMPPNamespaces.receipts), XMLElement(name: "composing", namespace: XMPPNamespaces.chatStates)],
            id: "m1"
        )
        message.element.addChild(XMLElement(name: "received", namespace: XMPPNamespaces.receipts, attributes: ["id": "x1"]))
        message.element.addChild(XMLElement(name: "displayed", namespace: XMPPNamespaces.chatMarkers, attributes: ["id": "x1"]))
        message.element.addChild(XMLElement(name: "gone", namespace: XMPPNamespaces.chatStates))

        for module in [receipts, chatStates, parties.bob] as [any XMPPModule] {
            try module.handleMessage(message)
        }

        let recorder = parties.bobRecorder
        try await eventually { recorder.sentMessages.contains { $0.child(named: "received")?.attribute("id") == "m1" } }
        let states: [ChatState] = parties.bobRecorder.events.compactMap { if case let .chatStateChanged(_, state, _) = $0 { state } else { nil } }
        #expect(states == [.composing])
        #expect(!parties.bobRecorder.events.contains { if case .deliveryReceiptReceived = $0 { true } else { false } })
        #expect(!parties.bobRecorder.events.contains { if case .chatMarkerReceived = $0 { true } else { false } })
    }

    /// The empty message completes the session the key exchange started, so the sender stops repeating it. It carries
    /// nothing anyone is shown.
    @Test func `a key exchange is answered with an empty message, which advances the sender's session and shows nothing`() async throws {
        let first = try await parties.aliceSends([bodyElement("one")], id: "m1")
        try parties.bob.handleMessage(first)
        let recorder = parties.bobRecorder
        try await eventually { !recorder.sentMessages.isEmpty }
        var reply = try #require(parties.bobRecorder.sentMessages.first)
        reply.attributes["from"] = "bob@example.com/laptop"

        try parties.alice.handleMessage(XMPPMessage(element: reply))
        let second = try await parties.aliceSends([bodyElement("two")], id: "m2")

        #expect(reply.attribute("to") == "alice@example.com")
        #expect(reply.child(named: "encrypted")?.child(named: "header")?.child(named: "keys")?.attribute("jid") == "alice@example.com")
        #expect(reply.child(named: "encrypted")?.child(named: "payload") == nil)
        #expect(reply.child(named: "store", namespace: XMPPNamespaces.processingHints) != nil)
        #expect(parties.aliceRecorder.outcomes.isEmpty)
        #expect(parties.aliceRecorder.events.contains { if case .omemoSessionAdvanced = $0 { true } else { false } })
        #expect(try isKeyExchange(#require(first.element.child(named: "encrypted"))))
        #expect(try !isKeyExchange(#require(second.element.child(named: "encrypted"))))
    }

    /// A send that waits on the account's device list after encrypting for the contact must not put back the session
    /// it encrypted with, since a message received meanwhile moved that session on.
    @Test func `a session a reply confirms while a send waits stays confirmed`() async throws {
        let reached = AsyncSemaphore()
        let release = AsyncSemaphore()
        let aliceIdentity = parties.aliceIdentity
        let recorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("bob@example.com/laptop"))) { iq in
            guard iq.child(named: "pubsub")?.child(named: "items")?.attribute("node") == XMPPNamespaces.omemoDevices else {
                return bundleItems(for: aliceIdentity)
            }
            await reached.signal()
            await release.wait()
            return nil
        }
        let bob = recorder.installedModule(identity: parties.bobIdentity.data)
        var first = XMLElement(name: "message", attributes: ["from": "bob@example.com/laptop", "to": "alice@example.com/phone", "type": "chat", "id": "b1"])
        try await first.addChild(bob.encryptMessage(
            content: [bodyElement("one")], legacyBody: nil, time: testEnvelopeTime, to: parties.aliceJID, recipientDeviceIDs: [100], ownDeviceIDs: []
        ).omemo2)
        try parties.alice.handleMessage(XMPPMessage(element: first))
        let aliceRecorder = parties.aliceRecorder
        try await eventually { !aliceRecorder.sentMessages.isEmpty }
        var reply = try #require(aliceRecorder.sentMessages.first)
        reply.attributes["from"] = "alice@example.com/phone"

        let aliceJID = parties.aliceJID
        let waiting = Task {
            try await bob.encryptMessage(content: [bodyElement("two")], legacyBody: nil, time: testEnvelopeTime, to: aliceJID, recipientDeviceIDs: [100])
        }
        await reached.wait()
        try bob.handleMessage(XMPPMessage(element: reply))
        await release.signal()
        _ = try await waiting.value
        let third = try await bob.encryptMessage(
            content: [bodyElement("three")], legacyBody: nil, time: testEnvelopeTime, to: parties.aliceJID, recipientDeviceIDs: [100], ownDeviceIDs: []
        ).omemo2

        #expect(!isKeyExchange(third))
    }

    /// A send that fetched the contact's bundle to start a session must not replace the one the contact's key
    /// exchange started meanwhile, which the contact's next messages are encrypted with.
    @Test func `a session a key exchange starts while a send fetches the bundle is the one kept`() async throws {
        let reached = AsyncSemaphore()
        let release = AsyncSemaphore()
        let aliceIdentity = parties.aliceIdentity
        let recorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("bob@example.com/laptop"))) { _ in
            await reached.signal()
            await release.wait()
            return bundleItems(for: aliceIdentity)
        }
        let bob = recorder.installedModule(identity: parties.bobIdentity.data)
        let aliceJID = parties.aliceJID
        let sending = Task {
            try await bob.encryptMessage(content: [bodyElement("hi")], legacyBody: nil, time: testEnvelopeTime, to: aliceJID, recipientDeviceIDs: [100], ownDeviceIDs: [])
        }
        await reached.wait()
        try await bob.handleMessage(parties.aliceSends([bodyElement("one")], id: "m1"))
        await release.signal()
        let encrypted = try await sending.value.omemo2

        #expect(!isKeyExchange(encrypted))
        #expect(recorder.events.count { if case .omemoSessionEstablished = $0 { true } else { false } } == 1)
        var message = XMLElement(name: "message", attributes: ["from": "bob@example.com/laptop", "to": "alice@example.com/phone", "type": "chat", "id": "b1"])
        message.addChild(encrypted)
        try parties.alice.handleMessage(XMPPMessage(element: message))
        #expect(parties.aliceRecorder.decryptedEvents.map(\.message.body) == ["hi"])
    }

    /// When a key exchange overtakes a send's bundle fetch, the send encrypts with the key exchange's session. The key
    /// the answering bundle carries is never held.
    @Test func `a key exchange that overtakes a send's bundle fetch has its key held, not the bundle's`() async throws {
        let reached = AsyncSemaphore()
        let release = AsyncSemaphore()
        let otherIdentity = try makeTestOMEMOIdentity(deviceID: 100, preKeyIDs: [1])
        let recipient = try OMEMOMessageRecorder(account: #require(FullJID.parse("bob@example.com/laptop"))) { _ in
            await reached.signal()
            await release.wait()
            return bundleItems(for: otherIdentity)
        }
        let bob = recipient.installedModule(identity: parties.bobIdentity.data)
        let trustGuard = OMEMOTrustGuard()
        bob.configureTrustGuard(trustGuard)
        let aliceJID = parties.aliceJID
        let sending = Task {
            try await bob.encryptMessage(content: [bodyElement("hi")], legacyBody: nil, time: testEnvelopeTime, to: aliceJID, recipientDeviceIDs: [100], ownDeviceIDs: [])
        }
        await reached.wait()
        try await bob.handleMessage(parties.aliceSends([bodyElement("one")], id: "m1"))
        await release.signal()

        _ = try await sending.value

        #expect(trustGuard.heldFingerprint(peer: aliceJID, deviceID: 100) == omemoFingerprint(of: parties.aliceIdentity.identityKeyPair.publicKeyBytes, format: .omemo2))
    }

    /// The refused key exchange builds no session, so no empty message confirms one.
    @Test(arguments: [true, false])
    func `a key exchange from a device marked untrusted, or with another key than the one held, shows why and is not answered`(
        isUntrusted: Bool
    ) async throws {
        let trustGuard = OMEMOTrustGuard()
        trustGuard.mergeRow(
            peer: parties.aliceJID, deviceID: 100, fingerprint: isUntrusted ? "" : unrelatedFingerprint(), decision: isUntrusted ? .untrusted : .undecided
        )
        parties.bob.configureTrustGuard(trustGuard)

        try await parties.bob.handleMessage(parties.aliceSends([bodyElement("hi")], id: "m1"))

        #expect(parties.bobRecorder.outcomes.map(\.reason) == [isUntrusted ? .untrustedDevice : .changedIdentityKey])
        #expect(parties.bobRecorder.sessionAdvances == 0)
        #expect(parties.bobRecorder.sentMessages.isEmpty)
    }

    /// A sender repeats its key exchange until it hears back, so each of its messages is refused on its own rather than
    /// taken for a replay. Once the device is trusted again, the next one decrypts.
    @Test func `every message from a refused device shows why, and a later trust lets the next one through`() async throws {
        let trustGuard = OMEMOTrustGuard()
        let alicesKey = omemoFingerprint(of: parties.aliceIdentity.identityKeyPair.publicKeyBytes, format: .omemo2)
        trustGuard.mergeRow(peer: parties.aliceJID, deviceID: 100, fingerprint: alicesKey, decision: .untrusted)
        parties.bob.configureTrustGuard(trustGuard)
        for id in ["m1", "m2"] {
            try await parties.bob.handleMessage(parties.aliceSends([bodyElement(id)], id: id))
        }

        trustGuard.mergeRow(peer: parties.aliceJID, deviceID: 100, fingerprint: alicesKey, decision: .granted)
        try await parties.bob.handleMessage(parties.aliceSends([bodyElement("m3")], id: "m3"))

        #expect(parties.bobRecorder.outcomes.map(\.reason) == [.untrustedDevice, .untrustedDevice, nil])
        #expect(parties.bobRecorder.decryptedEvents.map(\.message.body) == ["m3"])
    }

    /// XEP-0384 §8 lets the session of a device marked untrusted decrypt. A session whose key contradicts the one held for
    /// the device does not.
    @Test(arguments: [true, false])
    func `a message through a session that contradicts the held key shows why, and one from a device marked untrusted decrypts`(
        contradicts: Bool
    ) async throws {
        try await parties.bob.handleMessage(parties.aliceSends([bodyElement("one")], id: "m1"))
        let recorder = parties.bobRecorder
        try await eventually { !recorder.sentMessages.isEmpty }
        var reply = try #require(recorder.sentMessages.first)
        reply.attributes["from"] = "bob@example.com/laptop"
        try parties.alice.handleMessage(XMPPMessage(element: reply))
        let trustGuard = OMEMOTrustGuard()
        let aliceFingerprint = omemoFingerprint(of: parties.aliceIdentity.identityKeyPair.publicKeyBytes, format: .omemo2)
        trustGuard.mergeRow(
            peer: parties.aliceJID, deviceID: 100, fingerprint: contradicts ? unrelatedFingerprint() : aliceFingerprint,
            decision: contradicts ? .undecided : .untrusted
        )
        parties.bob.configureTrustGuard(trustGuard)
        let second = try await parties.aliceSends([bodyElement("two")], id: "m2")
        let secondEncrypted = try #require(second.element.child(named: "encrypted"))
        try #require(!isKeyExchange(secondEncrypted))

        try parties.bob.handleMessage(second)

        #expect(recorder.outcomes.last?.reason == (contradicts ? .changedIdentityKey : nil))
        #expect(recorder.decryptedEvents.map(\.message.body) == (contradicts ? ["one"] : ["one", "two"]))
    }

    @Test func `the sender gets a heartbeat once a message numbered 53 arrives in its run on one ratchet key, and only once`() async throws {
        let recorder = parties.bobRecorder
        for index in 0 ... 53 {
            try await parties.bob.handleMessage(parties.aliceSends([bodyElement("\(index)")], id: "m\(index)"))
            if index == 52 {
                // Message 0's key exchange is answered right away, and the run's heartbeat comes only with its 54th message.
                try await eventually { recorder.sentMessages.count == 1 }
            }
        }
        try await eventually { recorder.sentMessages.count == 2 }

        try await parties.bob.handleMessage(parties.aliceSends([bodyElement("54")], id: "m54"))

        #expect(parties.bobRecorder.decryptedEvents.count == 55)
        #expect(parties.bobRecorder.sessionAdvances == 2)
    }

    /// Only the sender's current ratchet key asks for a heartbeat, so a late message from its run before does not.
    @Test func `a late message numbered 53 or higher on the sender's previous ratchet key gets no heartbeat`() async throws {
        let recorder = parties.bobRecorder
        var earlierRun: [XMPPMessage] = []
        for index in 0 ... 53 {
            try await earlierRun.append(parties.aliceSends([bodyElement("\(index)")], id: "m\(index)"))
        }
        try parties.bob.handleMessage(earlierRun[0])
        try await eventually { recorder.sentMessages.count == 1 }
        var reply = try #require(recorder.sentMessages.first)
        reply.attributes["from"] = "bob@example.com/laptop"
        try parties.alice.handleMessage(XMPPMessage(element: reply))
        try await parties.bob.handleMessage(parties.aliceSends([bodyElement("next run")], id: "n0"))

        try parties.bob.handleMessage(earlierRun[53])

        #expect(parties.bobRecorder.decryptedEvents.map(\.message.body) == ["0", "next run", "53"])
        #expect(parties.bobRecorder.sessionAdvances == 1)
    }

    /// The fetch lets the device be trusted and encrypted to. Each sender's list is fetched once, so devices that stay off
    /// it, or made-up device ids, cost one fetch, not one per message or per device.
    @Test func `messages from devices their sender's list leaves out fetch that list once`() async throws {
        let bobIdentity = parties.bobIdentity
        let tabletRecorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("alice@example.com/tablet"))) { _ in bundleItems(for: bobIdentity) }
        let tablet = try tabletRecorder.installedModule(identity: makeTestOMEMOIdentity(deviceID: 101, preKeyIDs: [1]).data)
        let encrypted = try await tablet.encryptMessage(
            content: [bodyElement("m3")], legacyBody: nil, time: testEnvelopeTime, to: parties.bobJID, recipientDeviceIDs: [200], ownDeviceIDs: []
        ).omemo2
        var fromTablet = XMLElement(name: "message", attributes: ["from": "alice@example.com/tablet", "to": "bob@example.com/laptop", "type": "chat", "id": "m3"])
        fromTablet.addChild(encrypted)

        for id in ["m1", "m2"] {
            try await parties.bob.handleMessage(parties.aliceSends([bodyElement(id)], id: id))
        }
        let recorder = parties.bobRecorder
        try await eventually { recorder.deviceListFetches == ["alice@example.com"] }
        try parties.bob.handleMessage(XMPPMessage(element: fromTablet))

        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.deviceListFetches == ["alice@example.com"])
    }

    @Test func `a message from an unlisted device without a session fetches its sender's list, though it cannot be decrypted`() async throws {
        try await parties.bob.handleMessage(parties.aliceSends([bodyElement("one")], id: "m1"))
        let bobRecorder = parties.bobRecorder
        try await eventually { !bobRecorder.sentMessages.isEmpty }
        var reply = try #require(bobRecorder.sentMessages.first)
        reply.attributes["from"] = "bob@example.com/laptop"
        try parties.alice.handleMessage(XMPPMessage(element: reply))
        let confirmed = try await parties.aliceSends([bodyElement("two")], id: "m2")
        let recorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("bob@example.com/laptop")))
        let freshBob = recorder.installedModule(identity: parties.bobIdentity.data)

        try freshBob.handleMessage(confirmed)

        #expect(try !isKeyExchange(#require(confirmed.element.child(named: "encrypted"))))
        #expect(recorder.outcomes.map(\.reason) == [.decryptionFailed])
        try await eventually { recorder.deviceListFetches == ["alice@example.com"] }
    }

    @Test(arguments: [true, false])
    func `a message not encrypted for this device is reported when it has a payload`(hasPayload: Bool) async throws {
        var message = try await parties.aliceSends([bodyElement("hi")], id: "m1", deviceIDs: [999])
        if !hasPayload {
            try removePayload(from: &message)
        }

        try parties.bob.handleMessage(message)

        #expect(parties.bobRecorder.outcomes.map(\.reason) == (hasPayload ? [.notForThisDevice] : []))
    }

    /// The bounce carries the keys this device wrote for others, so it would read as one not encrypted for it.
    @Test func `an error bounce of a message this device sent is neither shown nor reported`() async throws {
        let encrypted = try await parties.bob.encryptMessage(
            content: [bodyElement("hi")], legacyBody: nil, time: testEnvelopeTime, to: parties.aliceJID, recipientDeviceIDs: [100], ownDeviceIDs: []
        ).omemo2
        var bounce = XMLElement(name: "message", attributes: ["from": "alice@example.com", "to": "bob@example.com/laptop", "type": "error", "id": "m1"])
        bounce.addChild(encrypted)
        bounce.addChild(XMLElement(name: "error", attributes: ["type": "cancel"]))
        let message = XMPPMessage(element: bounce)

        try parties.bob.handleMessage(message)
        let forwarded = parties.bob.receiveForwardedMessage(message)

        #expect(parties.bobRecorder.outcomes.isEmpty)
        #expect(forwarded == nil)
    }

    /// A carbon's message is read for the caller to file, so none of it reaches the modules acting on live messages.
    @Test func `a message another of the account's devices sent reads from its carbon`() async throws {
        let bob2Recorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("bob@example.com/phone"))) { _ in bundleItems(for: parties.aliceIdentity) }
        bob2Recorder.answerBundle(of: parties.bobIdentity, for: 200)
        let bob2 = try bob2Recorder.installedModule(identity: makeTestOMEMOIdentity(deviceID: 300, preKeyIDs: [1]).data)
        let encrypted = try await bob2.encryptMessage(
            content: [bodyElement("sent elsewhere")], legacyBody: nil, time: testEnvelopeTime, to: parties.aliceJID, recipientDeviceIDs: [100], ownDeviceIDs: [200]
        ).omemo2
        var message = XMLElement(name: "message", attributes: ["from": "bob@example.com/phone", "to": "alice@example.com", "type": "chat", "id": "c1"])
        message.addChild(encrypted)

        let outcome = parties.bob.receiveForwardedMessage(XMPPMessage(element: message))

        guard case let .decrypted(decrypted) = outcome else {
            Issue.record("Expected the carbon's message to decrypt, got \(String(describing: outcome))")
            return
        }
        #expect(decrypted.message.body == "sent elsewhere")
        #expect(parties.bobRecorder.outcomes.isEmpty)
        #expect(parties.bobRecorder.dispatched.isEmpty)
    }

    @Test func `a carbon whose payload cannot be read is undecryptable whatever stands next to it in the clear`() async throws {
        var message = try await parties.aliceSends([bodyElement("hi")], id: "m1", deviceIDs: [999])
        message.body = "fallback"
        message.element.addChild(XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": "m0"]))

        let outcome = parties.bob.receiveForwardedMessage(message)

        #expect(outcome?.reason == .notForThisDevice)
    }
}

// MARK: - Helpers

/// An envelope with `body` as its content, padding, and `affixes` written out.
private func envelope(body: String, affixes: String) -> String {
    "<envelope xmlns='\(XMPPNamespaces.sce)'><content><body xmlns='\(XMPPNamespaces.client)'>\(body)</body></content><rpad>xyz</rpad>\(affixes)</envelope>"
}

private func removePayload(from message: inout XMPPMessage) throws {
    var encrypted = try #require(message.element.child(named: "encrypted", namespace: XMPPNamespaces.omemo))
    encrypted.children.removeAll { if case let .element(child) = $0 { child.name == "payload" } else { false } }
    message.element.children = [.element(encrypted)]
}

/// Alice (device 100) writes to bob (device 200), the account whose module is under test.
private struct Parties {
    let aliceJID = BareJID(localPart: "alice", domainPart: "example.com")!
    let bobJID = BareJID(localPart: "bob", domainPart: "example.com")!
    let aliceIdentity: TestOMEMOIdentity
    let bobIdentity: TestOMEMOIdentity
    let alice: OMEMOModule
    let aliceRecorder: OMEMOMessageRecorder
    let bob: OMEMOModule
    let bobRecorder: OMEMOMessageRecorder
    let mucModule: MUCModule

    static func make() async throws -> Parties {
        let aliceIdentity = try makeTestOMEMOIdentity(deviceID: 100, preKeyIDs: [1])
        let bobIdentity = try makeTestOMEMOIdentity(deviceID: 200, preKeyIDs: [7])
        let aliceRecorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("alice@example.com/phone"))) { iq in
            deviceListItems([200], answering: iq) ?? bundleItems(for: bobIdentity)
        }
        let bobRecorder = try OMEMOMessageRecorder(account: #require(FullJID.parse("bob@example.com/laptop"))) { _ in bundleItems(for: aliceIdentity) }
        let mucModule = MUCModule()
        mucModule.setUp(bobRecorder.context)
        return Parties(
            aliceIdentity: aliceIdentity, bobIdentity: bobIdentity,
            alice: aliceRecorder.installedModule(identity: aliceIdentity.data), aliceRecorder: aliceRecorder,
            bob: bobRecorder.installedModule(identity: bobIdentity.data, mucModule: mucModule), bobRecorder: bobRecorder,
            mucModule: mucModule
        )
    }

    /// A chat message from alice's phone to bob's laptop, encrypted for `deviceIDs` of bob's.
    func aliceSends(_ content: [XMLElement], id: String, deviceIDs: [UInt32] = [200]) async throws -> XMPPMessage {
        let encrypted = try await alice.encryptMessage(
            content: content, legacyBody: nil, time: testEnvelopeTime, to: bobJID, recipientDeviceIDs: deviceIDs, ownDeviceIDs: []
        ).omemo2
        var message = XMLElement(name: "message", attributes: ["from": "alice@example.com/phone", "to": "bob@example.com/laptop", "type": "chat", "id": id])
        message.addChild(encrypted)
        return XMPPMessage(element: message)
    }

    /// A message from alice to bob's device 200 whose payload is `envelope`, as another client could write it. A first
    /// message, never delivered, sets up alice's session.
    func aliceSends(
        envelope: String, id: String, type: XMPPMessage.MessageType = .chat, from: String = "alice@example.com/phone"
    ) async throws -> XMPPMessage {
        _ = try await aliceSends([], id: "setup")
        let payload = try OMEMOPayload(encrypting: Array(envelope.utf8), key: Array(repeating: 1, count: OMEMOPayload.keyLength))
        let sessionKey = SessionKey(jid: bobJID, deviceID: 200, version: .omemo2)
        let key = try alice.state.withLock { state in
            guard var session = state.sessions[sessionKey] else { throw OMEMOModuleError.noSession }
            let key = try session.encryptKey(payload.keyMaterial)
            state.sessions[sessionKey] = session
            return key
        }
        let encrypted = alice.buildEncryptedElement(
            keys: [(bobJID, alice.buildKeyElement(deviceID: 200, data: key.data, isKex: key.isKex))],
            payload: Base64.encode(payload.ciphertext), senderDeviceID: 100
        )
        var message = XMLElement(name: "message", attributes: ["from": from, "to": "bob@example.com/laptop", "type": type.rawValue, "id": id])
        message.addChild(encrypted)
        return XMPPMessage(element: message)
    }

    /// Bob is in `room` with alice, whose real address the room shows when `aliceRevealed`.
    func bobJoins(_ room: BareJID, aliceRevealed: Bool) async throws {
        _ = try await mucModule.joinRoom(room, nickname: "bob")
        let jid = aliceRevealed ? " jid='alice@example.com/phone'" : ""
        try mucModule.handlePresence(XMPPPresence(element: stanza(
            "<presence from='\(room)/alice'><x xmlns='\(XMPPNamespaces.mucUser)'><item affiliation='member' role='participant'\(jid)/></x></presence>"
        )))
    }
}
