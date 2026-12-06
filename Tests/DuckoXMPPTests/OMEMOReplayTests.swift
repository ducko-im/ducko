import DuckoTestSupport
import Testing
@testable import DuckoXMPP

extension OMEMOModuleTests {
    /// A copy of a delivery this device already read, such as a room's history replayed on rejoin, shows nothing. Any
    /// other message that cannot be decrypted still shows as undecryptable.
    struct ReplayTests {
        private let recipient: TestOMEMOIdentity
        private let sender: OMEMOModule
        private let recipientModule: OMEMOModule
        private let recipientPeer = StubPEPPeer { iq in deviceListItems([100], answering: iq) }

        /// A session the sender started and the recipient confirmed, so the sender's messages carry no key exchange.
        init() async throws {
            let recipient = try makeTestOMEMOIdentity(deviceID: 200, preKeyIDs: [7])
            self.recipient = recipient
            self.sender = try makeInstalledModule(
                identity: makeTestOMEMOIdentity(deviceID: 100, preKeyIDs: [1]).data,
                peer: StubPEPPeer(account: peerJID) { iq in deviceListItems([200], answering: iq) ?? bundleItems(for: recipient) }
            )
            self.recipientModule = makeInstalledModule(identity: recipient.data, peer: recipientPeer)
            _ = try await recipientModule.decryptIncomingMessage(send("one"), from: .full(peerJID))
            try await reply("back")
        }

        private func send(_ plaintext: String) async throws -> XMLElement {
            try await sender.encryptMessage(plaintext: plaintext, to: recipientJID, recipientDeviceIDs: [200], ownDeviceIDs: []).omemo2
        }

        /// The recipient answers, so the sender's next message comes on a new ratchet key.
        private func reply(_ plaintext: String) async throws {
            let reply = try await recipientModule.encryptMessage(
                plaintext: plaintext, to: peerJID.bareJID, recipientDeviceIDs: [100], ownDeviceIDs: []
            ).omemo2
            _ = try sender.decryptIncomingMessage(reply, from: .full(#require(FullJID.parse("user@example.com/r"))))
        }

        private func deliver(_ encrypted: XMLElement, id: String, to module: OMEMOModule? = nil) throws {
            var message = XMLElement(name: "message", attributes: ["from": peerJID.description, "id": id])
            message.addChild(encrypted)
            try (module ?? recipientModule).handleMessage(XMPPMessage(element: message))
        }

        @Test func `A message delivered again under a new id shows nothing`() async throws {
            let answered = try await send("two")

            try deliver(answered, id: "m1")
            try deliver(answered, id: "m2")

            #expect(!isKeyExchange(answered))
            #expect(recipientPeer.encryptedMessageIDs == ["m1"])
            #expect(recipientPeer.undecryptableMessageIDs.isEmpty)
        }

        @Test func `A message read before two ratchet steps and a reload shows nothing when it comes again`() async throws {
            let early = try await send("two")
            try deliver(early, id: "early")
            try await reply("first answer")
            try await deliver(send("three"), id: "middle")
            try await reply("second answer")
            try await deliver(send("four"), id: "late")
            let restoredPeer = StubPEPPeer { iq in deviceListItems([100], answering: iq) }
            let restored = makeInstalledModule(identity: recipient.data, peer: restoredPeer)
            restored.restoreSessions(recipientModule.allSessionEntries())

            try deliver(early, id: "early again", to: restored)
            try await deliver(send("five"), id: "next", to: restored)

            #expect(restoredPeer.encryptedMessageIDs == ["next"])
            #expect(restoredPeer.undecryptableMessageIDs.isEmpty)
        }

        @Test func `A message read before with another payload shows as undecryptable`() async throws {
            let read = try await send("two")
            try deliver(read, id: "read")
            let other = try await send("three")
            var changed = read
            changed.setChildText(named: "payload", to: other.childText(named: "payload"))

            try deliver(changed, id: "changed")

            #expect(recipientPeer.encryptedMessageIDs == ["read", "changed"])
            #expect(recipientPeer.undecryptableMessageIDs == ["changed"])
        }

        /// The recipient keeps at most `maxSkippedMessages` skipped keys, so the first of a long run of skipped messages
        /// loses its key before it arrives. It was never read, so it is no copy.
        @Test func `A message whose skipped key was evicted shows as undecryptable on its first delivery`() async throws {
            var messages: [XMLElement] = []
            for number in 0 ... OMEMODoubleRatchetSession.maxSkippedMessages + 2 {
                try await messages.append(send("message \(number)"))
            }

            try deliver(messages[OMEMODoubleRatchetSession.maxSkippedMessages], id: "skipping")
            try deliver(messages[OMEMODoubleRatchetSession.maxSkippedMessages + 2], id: "evicting")
            try deliver(messages[0], id: "evicted")

            #expect(recipientPeer.undecryptableMessageIDs == ["evicted"])
        }

        @Test func `A session record keeps the deliveries read through it`() async throws {
            try await deliver(send("two"), id: "read")

            let record = try #require(recipientModule.allSessionEntries().first)
            let restored = try OMEMOSession(serialized: record.sessionData, associatedData: record.associatedData)

            #expect(record.sessionData.starts(with: Array("OMEMO 2 session 2".utf8)))
            #expect(restored.readDeliveries.count == 1)
            #expect(restored.serialized == record.sessionData)
        }
    }
}

private let recipientJID = BareJID(localPart: "user", domainPart: "example.com")!
private let peerJID = FullJID.parse("peer@example.com/i")!
