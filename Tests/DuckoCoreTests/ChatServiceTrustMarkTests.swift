import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let contact = BareJID(localPart: "bob", domainPart: "example.com")!
private let carol = BareJID(localPart: "carol", domainPart: "example.com")!

/// Showing a stored message without its mark once the devices behind it are trusted. The marks are never taken off for a
/// device or a chat that nobody can tell the trust of.
@MainActor
struct ChatServiceTrustMarkTests {
    private nonisolated static func key(_ byte: UInt8) -> String {
        omemoFingerprint(of: [UInt8](repeating: byte, count: 32), format: .omemo2)
    }

    private nonisolated static func device(_ deviceID: UInt32, of jid: BareJID = contact, key: String? = nil) -> OMEMOSenderDevice {
        OMEMOSenderDevice(jid: jid, deviceID: deviceID, fingerprint: key ?? self.key(UInt8(deviceID)))
    }

    private func trust(_ device: OMEMOSenderDevice, in harness: EncryptedSendHarness) async throws {
        try await harness.omemoService.trustDevice(
            accountID: harness.accountID, peerJID: device.jid.description, deviceID: device.deviceID, fingerprint: device.fingerprint
        )
    }

    private func chatID(in harness: EncryptedSendHarness, _ type: Conversation.ConversationType = .chat) throws -> UUID {
        try #require(harness.chatService.openConversations.first { $0.type == type }).id
    }

    /// Stores a message that arrived marked with `device`, or with none when it is nil.
    private func addMarked(by device: OMEMOSenderDevice?, in chatID: UUID, of harness: EncryptedSendHarness) async -> ChatMessage {
        let message = ChatMessage(
            id: UUID(), conversationID: chatID, stanzaID: "m1", fromJID: contact.description, body: "hello", timestamp: Date(), isOutgoing: false,
            isDelivered: false, isEdited: false, type: "chat", isEncrypted: true, isFromUntrustedDevice: true, untrustedDevice: device
        )
        await harness.transcripts.addMessage(message)
        return message
    }

    /// Whether the one message of the chat shows its mark.
    private func isMarked(in chatID: UUID, of harness: EncryptedSendHarness) async throws -> Bool {
        let messages = try await harness.chatService.fetchMessageHistory(for: chatID, before: nil, limit: 10)
        try #require(messages.count == 1)
        return messages[0].isFromUntrustedDevice
    }

    enum Read: CaseIterable {
        case chat, day, search, byID
    }

    @Test(arguments: Read.allCases)
    func `each read that shows messages leaves the mark of a trusted device out, and the stored message keeps it`(read: Read) async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let chatID = try chatID(in: harness)
        let message = await addMarked(by: Self.device(1), in: chatID, of: harness)
        let chatService = harness.chatService
        let marks = {
            let messages: [ChatMessage] = switch read {
            case .chat: try await chatService.fetchShownMessages(for: chatID, before: nil, limit: 10)
            case .day: try await chatService.fetchMessageHistory(for: chatID, on: message.timestamp)
            case .search: try await chatService.searchTranscriptMessages(query: "hello", in: [chatID], limit: 10).flatMap(\.messages)
            case .byID: await Array(chatService.fetchMessages(withIDs: [message.id], in: chatID).values)
            }
            return messages.map(\.isFromUntrustedDevice)
        }
        #expect(try await marks() == [true])

        try await trust(Self.device(1), in: harness)

        #expect(try await marks() == [false])
        #expect(try await harness.transcripts.findMessage(id: message.id, conversationID: chatID)?.isFromUntrustedDevice == true)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test(arguments: [1, 2] as [UInt32], [contact, carol])
    func `a message changed from a second untrusted device stays marked until both are trusted`(first: UInt32, secondOwner: BareJID) async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let chatID = try chatID(in: harness, .groupchat)
        let devices = [Self.device(1), Self.device(2, of: secondOwner)]
        let message = await addMarked(by: devices[0], in: chatID, of: harness)
        try await harness.transcripts.appendAmendment(
            TranscriptAmendment(action: .edit, targetMessageID: message.id, body: "bye", untrustedDevice: devices[1]),
            conversationID: chatID
        )

        try await trust(devices[first == 1 ? 0 : 1], in: harness)
        #expect(try await isMarked(in: chatID, of: harness))
        try await trust(devices[first == 1 ? 1 : 0], in: harness)
        #expect(try await !isMarked(in: chatID, of: harness))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    struct KeptMark: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let device: OMEMOSenderDevice?
    }

    /// The device that is trusted is bob's device 1 under its own key.
    @Test(arguments: [
        KeptMark(testDescription: "another key under the same id", device: device(1, key: key(9))),
        KeptMark(testDescription: "another owner's device with the same id", device: device(1, of: carol)),
        KeptMark(testDescription: "a key that could not be read", device: device(1, key: "")),
        KeptMark(testDescription: "no device", device: nil)
    ], [false, true])
    func `a mark the trusted device does not stand behind stays`(mark: KeptMark, trustOnFirstUse: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: trustOnFirstUse)
        let chatID = try chatID(in: harness)
        _ = await addMarked(by: mark.device, in: chatID, of: harness)

        try await trust(Self.device(1), in: harness)

        #expect(try await isMarked(in: chatID, of: harness))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// A record of an earlier version marked the message, and a device that is named changed it since.
    @Test func `a message marked once without a device stays marked when the device that changed it is trusted`() async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let chatID = try chatID(in: harness)
        let message = await addMarked(by: nil, in: chatID, of: harness)
        try await harness.transcripts.appendAmendment(
            TranscriptAmendment(action: .edit, targetMessageID: message.id, body: "bye", untrustedDevice: Self.device(1)),
            conversationID: chatID
        )

        try await trust(Self.device(1), in: harness)

        #expect(try await isMarked(in: chatID, of: harness))
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    /// As in Chat History, `ducko history` and a search, which also read without a connection. An imported chat can have no
    /// account.
    @Test(arguments: [false, true])
    func `a chat that is not loaded loses the mark offline too, and one without an account keeps it`(hasAccount: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let chat = Conversation(
            id: UUID(), accountID: hasAccount ? harness.accountID : nil, importSourceJID: hasAccount ? nil : testJIDString, jid: carol, type: .chat,
            isMuted: false, unreadCount: 0, createdAt: Date()
        )
        try await harness.chatService.store.upsertConversation(chat)
        _ = await addMarked(by: Self.device(1, of: carol), in: chat.id, of: harness)
        try await trust(Self.device(1, of: carol), in: harness)
        await harness.accountService.disconnect(accountID: harness.accountID)
        try #require(!harness.chatService.openConversations.contains { $0.id == chat.id })

        #expect(try await isMarked(in: chat.id, of: harness) == !hasAccount)
    }

    enum Decision: CaseIterable {
        case trust, untrust, resetWithChangedKey
    }

    /// An open chat reads its messages again when its revision changes.
    @Test(arguments: Decision.allCases)
    func `a stored decision about a contact's device has the account's open rooms read their messages again`(decision: Decision) async throws {
        let harness = try await EncryptedSendHarness.connect(trustOnFirstUse: false)
        let roomID = try chatID(in: harness, .groupchat)
        let trustGuard = harness.omemoService.trustGuard(forAccountJID: testJIDString)
        let before = harness.chatService.messagesRevisions[roomID, default: 0]

        switch decision {
        case .trust: try await trust(Self.device(1), in: harness)
        case .untrust: try await harness.omemoService.untrustDevice(accountID: harness.accountID, peerJID: contact.description, deviceID: 1)
        case .resetWithChangedKey:
            _ = trustGuard.prepareGrant(peer: contact, deviceID: 200, fingerprint: Self.key(1))
            let report = try await harness.omemoService.resetSessions(peerJID: contact.description, deviceID: 200, accountID: harness.accountID)
            guard case .keyChanged? = report.devices.first?.outcome else { Issue.record("Expected a changed key, got \(report)"); return }
        }

        #expect(harness.chatService.messagesRevisions[roomID, default: 0] == before + 1)
        await harness.accountService.disconnect(accountID: harness.accountID)
    }
}
