import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let contact = BareJID(localPart: "bob", domainPart: "example.com")!

/// A message decrypted from a device the user has not trusted for encryption is marked, so the user can tell it from
/// one sent by a device they trust.
@MainActor
struct ChatServiceEncryptedSenderTrustTests {
    enum Origin: CaseIterable {
        case live, carbon
    }

    @Test(arguments: Origin.allCases, [OMEMOTrustLevel.trusted, .untrusted])
    func `a decrypted message is marked when its sending device's trust row does not allow encrypting to it`(
        origin: Origin, trust: OMEMOTrustLevel
    ) async throws {
        let harness = try await EncryptedSendHarness.connect()
        try await harness.omemoStore.saveTrust(OMEMOTrust(
            accountJID: testJIDString, peerJID: contact.description, deviceID: 200, fingerprint: "", trustLevel: trust
        ))
        let message = try await harness.sentByBob("hello", id: "b1")

        switch origin {
        case .live:
            let module = try #require(await harness.accountService.client(for: harness.accountID)?.module(ofType: OMEMOModule.self))
            let outcome = try #require(module.receiveForwardedMessage(message))
            await harness.chatService.handleEvent(
                .omemoEncryptedMessageReceived(message: message, outcome: outcome, roomAuthor: nil), accountID: harness.accountID
            )
        case .carbon:
            await harness.omemoService.handleEncryptedCarbon(
                ForwardedMessage(message: message, timestamp: nil), isOutgoing: false, accountID: harness.accountID
            )
        }

        let stored = try #require(await harness.transcripts.messages.last)
        #expect(stored.body == "hello")
        #expect(stored.isFromUntrustedDevice == (trust == .untrusted))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    private func takeUp(_ message: XMPPMessage, as outcome: OMEMOReceiveOutcome, in harness: EncryptedSendHarness) async {
        await harness.chatService.handleEvent(
            .omemoEncryptedMessageReceived(message: message, outcome: outcome, roomAuthor: nil), accountID: harness.accountID
        )
    }

    private func read(_ message: XMPPMessage, in harness: EncryptedSendHarness) async throws -> OMEMOReceiveOutcome {
        let module = try #require(await harness.accountService.client(for: harness.accountID)?.module(ofType: OMEMOModule.self))
        return try #require(module.receiveForwardedMessage(message))
    }

    private func bobsKey(in harness: EncryptedSendHarness) throws -> String {
        try omemoFingerprint(of: OMEMOIdentityKeyPair(rawRepresentation: harness.bob.identityKeyRaw).publicKeyBytes, format: .omemo2)
    }

    private func setTrust(_ trust: OMEMOTrustLevel, key: String, in harness: EncryptedSendHarness) async throws {
        let (accountID, jid) = (harness.accountID, contact.description)
        if trust == .untrusted {
            try await harness.omemoService.untrustDevice(accountID: accountID, peerJID: jid, deviceID: 200)
        } else {
            try await harness.omemoService.trustDevice(accountID: accountID, peerJID: jid, deviceID: 200, fingerprint: key)
        }
    }

    @Test func `a message from an undecided device loses its mark once the device is trusted, and gets it back when the trust is withdrawn`() async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let message = try await harness.sentByBob("hello", id: "b1")
        let key = try bobsKey(in: harness)

        try await takeUp(message, as: read(message, in: harness), in: harness)

        let stored = try #require(await harness.transcripts.messages.last)
        #expect(stored.untrustedDevices == [OMEMOSenderDevice(jid: contact, deviceID: 200, fingerprint: key)])
        #expect(await harness.chatService.loadMessages(for: stored.conversationID).map(\.isFromUntrustedDevice) == [true])
        try await setTrust(.trusted, key: key, in: harness)
        #expect(await harness.chatService.loadMessages(for: stored.conversationID).map(\.isFromUntrustedDevice) == [false])
        try await setTrust(.untrusted, key: key, in: harness)
        #expect(await harness.chatService.loadMessages(for: stored.conversationID).map(\.isFromUntrustedDevice) == [true])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test func `a message that arrived while its device was trusted is not marked when the trust is withdrawn`() async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let message = try await harness.sentByBob("hello", id: "b1")
        let key = try bobsKey(in: harness)
        try await setTrust(.trusted, key: key, in: harness)

        try await takeUp(message, as: read(message, in: harness), in: harness)
        try await setTrust(.untrusted, key: key, in: harness)

        let stored = try #require(await harness.transcripts.messages.last)
        #expect(await harness.chatService.loadMessages(for: stored.conversationID).map(\.isFromUntrustedDevice) == [false])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// A reset replaces the key held for the device after the message was read, and the user approves the new one before the
    /// message is filed.
    @Test func `a message read through a key that was replaced before it is filed stays marked, and records no request`() async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let message = try await harness.sentByBob("hello", id: "b1")
        let oldKey = try bobsKey(in: harness)
        let outcome = try await read(message, in: harness)
        let newKey = omemoFingerprint(of: [UInt8](repeating: 0xBB, count: 32), format: .omemo2)
        let trustGuard = harness.omemoService.trustGuard(forAccountJID: testJIDString)
        _ = trustGuard.replaceHeldKey(peer: contact, deviceID: 200, fingerprint: newKey)
        try await setTrust(.trusted, key: newKey, in: harness)

        await takeUp(message, as: outcome, in: harness)
        var optOut = XMPPMessage(type: .chat, id: "b2")
        optOut.element.addChild(DuckoXMPP.XMLElement(name: "opt-out", namespace: XMPPNamespaces.omemo))
        await takeUp(makeEncryptedStanza(from: .bare(contact), id: "b2"), as: .decrypted(OMEMODecryptedMessage(
            message: optOut, sentTime: nil, senderJID: contact, senderDeviceID: 200, senderFingerprint: oldKey
        )), in: harness)

        let stored = try #require(await harness.transcripts.messages.last)
        #expect(stored.untrustedDevices == [OMEMOSenderDevice(jid: contact, deviceID: 200, fingerprint: oldKey)])
        #expect(await harness.chatService.loadMessages(for: stored.conversationID).map(\.isFromUntrustedDevice) == [true])
        #expect(harness.chatService.openConversations.first { $0.jid == contact }?.plaintextRequest == nil)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test(arguments: [false, true])
    func `a message whose key could not be read goes by its device only while Trust On First Use is on`(trustOnFirstUse: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: trustOnFirstUse)
        try await setTrust(.trusted, key: bobsKey(in: harness), in: harness)

        let stanza = makeEncryptedStanza(from: .bare(contact), id: "b1")
        await takeUp(stanza, as: encryptedOutcome(of: stanza, body: "hello", senderDeviceID: 200), in: harness)

        let stored = try #require(await harness.transcripts.messages.last)
        #expect(stored.isFromUntrustedDevice == !trustOnFirstUse)
        #expect(await harness.chatService.loadMessages(for: stored.conversationID).map(\.isFromUntrustedDevice) == [!trustOnFirstUse])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }
}
