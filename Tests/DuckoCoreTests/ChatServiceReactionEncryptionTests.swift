import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let account = BareJID.parse(testJIDString)!
private let contact = BareJID(localPart: "bob", domainPart: "example.com")!
private let room = BareJID(localPart: "room", domainPart: "conference.example.com")!
private typealias ChatServiceError = ChatService.ChatServiceError

/// Whether a reaction in an encrypted chat, or to an encrypted message, goes out encrypted, in the clear or not at all.
/// Legacy OMEMO encrypts a body alone, so one device that reads nothing newer puts the reaction in the clear.
@MainActor
struct ChatServiceReactionEncryptionTests {
    // MARK: - Encrypted

    @Test(arguments: [false, true])
    func `a reaction whose devices all read OMEMO 2 is inside the envelope alone, and the other side applies it`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(otherOwnDevices: [101])

        #expect(try await harness.react(inRoom: inRoom) == ChatService.ReactionToggle(isOn: true, encryption: .encrypted))

        let sent = try await #require(harness.sentMessages().first)
        #expect(names(in: sent) == ["encrypted", "encryption", "origin-id", "store"])
        let inner = try #require(try harness.read(sent, asDeviceWith: harness.bob, of: contact))
        #expect(names(in: inner.element).filter { $0 != "origin-id" } == ["reactions"])
        #expect(try await appliedByBob(inner, inRoom: inRoom) == [["👍"]])
        #expect(await !harness.goesUnencrypted(inRoom: inRoom))
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `a reaction to an encrypted message is encrypted in a chat with encryption off, and one to another message is not`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(encryptionEnabled: false)

        #expect(try await harness.react(inRoom: inRoom, toEncrypted: true) == ChatService.ReactionToggle(isOn: true, encryption: .encrypted))
        #expect(try await harness.react(inRoom: inRoom, toEncrypted: false) == ChatService.ReactionToggle(isOn: true, encryption: .notNeeded))

        #expect(try await harness.sentMessages().map { names(in: $0) } == [["encrypted", "encryption", "origin-id", "store"], clearShape])
        await harness.close()
    }

    // MARK: - In the Clear

    enum LegacyOwner: CaseIterable {
        case contact, user
    }

    @Test(arguments: [false, true], LegacyOwner.allCases)
    func `one device that reads only legacy OMEMO puts the reaction in the clear, and the outcome says so`(inRoom: Bool, owner: LegacyOwner) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: owner == .contact ? [contact: [201]] : [account: [101]])

        #expect(await harness.goesUnencrypted(inRoom: inRoom))
        #expect(try await harness.react(inRoom: inRoom) == ChatService.ReactionToggle(isOn: true, encryption: .missing))

        let sent = try await #require(harness.sentMessages().first)
        #expect(names(in: sent) == clearShape)
        #expect(XMPPMessage(element: sent).reactions == MessageReactions(to: "m1", emojis: ["👍"]))
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `without the user knowing, no reaction goes out in the clear, nor does the removal of one`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        let notice = "Reactions here aren't encrypted. React again to send it anyway."

        var error = await #expect(throws: ChatServiceError.self) { try await harness.react(inRoom: inRoom, acceptsUnencrypted: false) }
        #expect(error?.errorDescription == notice)
        try await expectNoTrace(in: harness)

        let chat = try #require(harness.chat(inRoom: inRoom))
        let message = encryptedMessage(in: chat, isEncrypted: true)
        await harness.transcripts.addMessage(message)
        let click = { (acceptsUnencrypted: Bool) in
            try await harness.chatService.toggleReaction("👍", on: message, in: chat, acceptsUnencrypted: acceptsUnencrypted, accountID: harness.accountID)
        }
        #expect(try await click(true).isOn)
        error = await #expect(throws: ChatServiceError.self) { try await click(false) }
        #expect(error?.errorDescription == notice)
        #expect(try await harness.sentMessages().count == 1)
        #expect(try await !click(true).isOn)
        await harness.close()
    }

    @Test func `without the user knowing, a reaction that can be encrypted or need not be goes out`() async throws {
        let harness = try await EncryptedSendHarness.connect(encryptionEnabled: false)

        #expect(try await harness.react(toEncrypted: true, acceptsUnencrypted: false).encryption == .encrypted)
        #expect(try await harness.react(toEncrypted: false, acceptsUnencrypted: false).encryption == .notNeeded)
        await harness.close()
    }

    @Test func `a refusal that arrives before the end of a send in the clear still says that it was not encrypted`() async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        await harness.transport.blockSends { $0.hasPrefix("<message") }
        let click = Task { try await harness.react() }
        try #require(await boundedOutcome(timeout: arrivalTimeout) { await harness.transport.waitForBlockedSend() } != nil)
        let stanzaID = try #require(harness.chatService.sentReactions[harness.accountID]?.keys.first)
        let error = XMPPStanzaError(errorType: .modify, condition: .notAcceptable)
        await harness.chatService.handleEvent(.messageError(messageID: stanzaID, from: .bare(contact), error: error), accountID: harness.accountID)
        await harness.transport.releaseBlockedSends()

        let refusal = await #expect(throws: ChatServiceError.self) { try await click.value }
        #expect(refusal?.errorDescription == "The reaction was refused. It was not encrypted.")
        await harness.close()
    }

    /// Whether a reaction would go out in the clear is asked as if the chat were encrypted, for an encrypted message in it.
    @Test func `in a chat with encryption off, a legacy device puts only a reaction to an encrypted message on record as unencrypted`() async throws {
        let harness = try await EncryptedSendHarness.connect(encryptionEnabled: false, legacyDeviceLists: [contact: [201]])

        #expect(await harness.goesUnencrypted(inRoom: false))
        #expect(try await harness.react(toEncrypted: false).encryption == .notNeeded)
        #expect(try await harness.react(toEncrypted: true).encryption == .missing)
        await harness.close()
    }

    // MARK: - Devices That Do Not Decide

    /// This device sends the reaction and receives nothing.
    @Test(arguments: [false, true])
    func `this device missing from its own OMEMO 2 list changes nothing`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [account: [100]])
        try await harness.dropOwnOMEMO2List()

        #expect(try await harness.react(inRoom: inRoom).encryption == .encrypted)

        #expect(try await harness.sentMessages().map { names(in: $0) } == [["encrypted", "encryption", "origin-id", "store"]])
        #expect(try await harness.omemoModule().listedVersions(of: account) == [100: [.legacy]])
        await harness.close()
    }

    @Test(arguments: [false, true], LegacyOwner.allCases)
    func `a legacy device the user distrusts does not decide`(inRoom: Bool, owner: LegacyOwner) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: owner == .contact ? [contact: [201]] : [account: [101]])
        try await harness.distrust(owner == .contact ? 201 : 101, of: owner == .contact ? contact : account)

        #expect(try await harness.react(inRoom: inRoom).encryption == .encrypted)
        #expect(await !harness.goesUnencrypted(inRoom: inRoom))
        await harness.close()
    }

    /// Its stored row still says trusted when the save of the user's decision failed.
    @Test(arguments: [false, true], LegacyOwner.allCases)
    func `a legacy device that only the trust guard refuses does not decide`(inRoom: Bool, owner: LegacyOwner) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: owner == .contact ? [contact: [201]] : [account: [101]])
        try await harness.distrust(owner == .contact ? 201 : 101, of: owner == .contact ? contact : account, savesRow: false)

        #expect(try await harness.react(inRoom: inRoom).encryption == .encrypted)
        #expect(await !harness.goesUnencrypted(inRoom: inRoom))
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `a legacy device the user distrusts while the devices are looked up does not decide`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        await harness.duringLookup { try await harness.distrust(201) }

        #expect(try await harness.react(inRoom: inRoom).encryption == .encrypted)
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `a legacy device the user distrusts once its trust was read does not decide`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        // The own devices come after the contact's.
        await harness.duringLookup {
            await harness.omemoStore.setBeforeDeviceLoad(of: contact.description) {
                await harness.duringLookup {
                    try await harness.omemoService.untrustDevice(accountID: harness.accountID, peerJID: contact.description, deviceID: 201)
                }
            }
        }

        #expect(try await harness.react(inRoom: inRoom).encryption == .encrypted)
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `with only a device that the trust guard refuses, nothing is sent`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect()
        try await harness.distrust(200, savesRow: false)

        await harness.expectNothingSent(inRoom: inRoom) { error in
            switch error {
            case .omemoNoTrustedDevicesInRoom(roomJID: room, untrustedJIDs: [contact]): inRoom
            case .omemoNoTrustedDevices(conversationJID: contact): !inRoom
            default: false
            }
        }
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `a legacy device that leaves its lists while the devices are looked up does not decide`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        await harness.duringLookup { try await harness.list(omemo2: [200], legacy: []) }

        #expect(try await harness.react(inRoom: inRoom).encryption == .encrypted)

        #expect(try await harness.sentMessages().map { names(in: $0) } == [["encrypted", "encryption", "origin-id", "store"]])
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `when the only device leaves its lists while the devices are looked up, nothing is sent`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect()
        await harness.duringLookup { try await harness.list(omemo2: [], legacy: []) }

        let error = await #expect(throws: ChatServiceError.self) { try await harness.react(inRoom: inRoom) }

        switch error {
        case .omemoNoTrustedDevicesInRoom: #expect(inRoom)
        case .omemoNoTrustedDevices: #expect(!inRoom)
        default: Issue.record("Threw \(String(describing: error))")
        }
        #expect(try await harness.sentMessages().isEmpty)
        await harness.close()
    }

    @Test(arguments: [false, true], [false, true])
    func `a device that turns legacy-only after the decision gets nothing, and nothing leaks`(inRoom: Bool, isOnlyDevice: Bool) async throws {
        // On both lists before, so it reads OMEMO 2, and its legacy bundle is there to encrypt for.
        let harness = try await EncryptedSendHarness.connect(
            contactDevices: isOnlyDevice ? [200] : [200, 201], legacyDeviceLists: [contact: isOnlyDevice ? [200] : [201]]
        )
        await harness.afterDecision {
            try await harness.list(omemo2: isOnlyDevice ? [] : [200], legacy: isOnlyDevice ? [200] : [201])
        }

        if isOnlyDevice {
            await #expect(throws: OMEMOModuleError.noUsableRecipientDevices) { try await harness.react(inRoom: inRoom) }
            #expect(try await harness.sentMessages().isEmpty)
            #expect(harness.chatService.sentReactions[harness.accountID]?.isEmpty == true)
        } else {
            #expect(try await harness.react(inRoom: inRoom).encryption == .encrypted)
            let sent = try await #require(harness.sentMessages().first)
            #expect(names(in: sent) == ["encrypted", "encryption", "origin-id", "store"])
            #expect(sent.child(named: "encrypted", namespace: XMPPNamespaces.omemo) != nil)
        }
        #expect(try await harness.legacyDevicesOfContact() == [isOnlyDevice ? 200 : 201])
        await harness.close()
    }

    // MARK: - Refused

    /// With a legacy device of the user's own, which alone would put the reaction in the clear.
    @Test(arguments: [false, true])
    func `without a trusted device of the recipients, nothing is sent`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [account: [101]])
        try await harness.distrust(200)

        await harness.expectNothingSent(inRoom: inRoom) { error in
            switch error {
            case .omemoNoTrustedDevicesInRoom(roomJID: room, untrustedJIDs: [contact]): inRoom
            case .omemoNoTrustedDevices(conversationJID: contact): !inRoom
            default: false
            }
        }
        await harness.close()
    }

    @Test(arguments: [false, true], OMEMOWireFormat.allCases)
    func `with an unreadable device list of a recipient, nothing is sent`(inRoom: Bool, failingList: OMEMOWireFormat) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [account: [101]], failingContactList: failingList)

        await harness.expectNothingSent(inRoom: inRoom) { error in
            if case .omemoDeviceListUnavailable(conversationJID: contact) = error { true } else { false }
        }
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `without the encryption service, nothing is sent`(inRoom: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        // The service holds it weakly.
        harness.chatService.setOMEMOService(OMEMOService(omemoStore: harness.omemoStore))

        await harness.expectNothingSent(inRoom: inRoom) { error in
            if case .omemoServiceUnavailable = error { true } else { false }
        }
        await harness.close()
    }

    @Test func `while the contact's request for unencrypted messages is unanswered, nothing is sent`() async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        try await harness.chatService.store.updateConversation(#require(harness.chat(inRoom: false)).id) {
            $0.plaintextRequest = PlaintextRequest(requester: contact.description, reason: nil, isConfirmed: false)
        }

        await harness.expectNothingSent(inRoom: false) { error in
            if case .plaintextRequested = error { true } else { false }
        }
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `in a room's private chat, no reaction goes to an encrypted message or with encryption on`(isChatEncrypted: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        let privateChat = Conversation(
            id: UUID(), accountID: harness.accountID, jid: room, type: .chat, isMuted: false, unreadCount: 0,
            encryptionEnabled: isChatEncrypted, occupantNickname: "bob", createdAt: Date()
        )
        try await harness.chatService.store.upsertConversation(privateChat)
        await harness.chatService.confirmJoin(of: room, accountID: harness.accountID)

        let error = await #expect(throws: ChatServiceError.self) { try await harness.react(in: privateChat, toEncrypted: !isChatEncrypted) }

        #expect(error?.errorDescription == "Encryption failed: a room's private chats are not encrypted")
        #expect(try await harness.sentMessages().isEmpty)
        #expect(await !harness.chatService.reactionsGoUnencrypted(in: privateChat, accountID: harness.accountID))
        await harness.close()
    }

    @Test func `in a room the user is not in, nothing would go out in the clear`() async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        let chat = try #require(harness.chat(inRoom: true))

        #expect(await !harness.chatService.reactionsGoUnencrypted(in: chat, accountID: harness.accountID))
        await harness.close()
    }

    // MARK: - Changes Meanwhile

    /// The click waits behind another change of the chat, and must not go by the setting it was made under.
    @Test func `encryption switched on while a reaction waits its turn encrypts it`() async throws {
        let harness = try await EncryptedSendHarness.connect(encryptionEnabled: false)
        let chat = try #require(harness.chat(inRoom: false))
        let release = AsyncSemaphore()
        let blocker = harness.chatService.enqueueOperation(in: chat.id, accountID: harness.accountID) { await release.wait() }
        let click = Task { try await harness.react(in: chat, toEncrypted: false) }
        try await eventually { harness.chatService.chatQueues[.conversation(chat.id)]?.pending == 2 }

        try await harness.chatService.store.updateConversation(chat.id) { $0.encryptionEnabled = true }
        await release.signal()
        _ = try await blocker.value

        #expect(try await click.value.encryption == .encrypted)
        #expect(try await harness.sentMessages().map { names(in: $0) } == [["encrypted", "encryption", "origin-id", "store"]])
        await harness.close()
    }

    @Test(arguments: [false, true])
    func `a room that puts the user out while a reaction is prepared gets none, and nothing is stored`(isEncryptedAlready: Bool) async throws {
        let harness = try await EncryptedSendHarness.connect()
        let kick: @MainActor @Sendable () async -> Void = {
            let me = RoomOccupant(nickname: "me", affiliation: .none, role: .none)
            await harness.chatService.handleEvent(
                .roomOccupantLeft(room: room, occupant: me, reason: .kicked(actor: nil, reason: nil), isSelf: true), accountID: harness.accountID
            )
        }
        if isEncryptedAlready {
            await harness.afterDecision(kick)
        } else {
            await harness.duringLookup(kick)
        }

        let error = await #expect(throws: ChatServiceError.self) { try await harness.react(inRoom: true) }

        guard case .notInRoom(room) = error else {
            Issue.record("Threw \(String(describing: error))")
            return
        }
        try await expectNoTrace(in: harness)
        await harness.close()
    }

    @Test func `a message retracted while a reaction to it is prepared gets none`() async throws {
        let harness = try await EncryptedSendHarness.connect(legacyDeviceLists: [contact: [201]])
        await harness.duringLookup {
            let message = try #require(await harness.transcripts.messages.first)
            try await harness.transcripts.appendAmendment(TranscriptAmendment(action: .retract, targetMessageID: message.id), conversationID: message.conversationID)
        }

        let error = await #expect(throws: ChatServiceError.self) { try await harness.react() }

        #expect(error?.errorDescription == "The message has been retracted")
        #expect(try await harness.sentMessages().isEmpty)
        await harness.close()
    }

    // MARK: - Helpers

    private func expectNoTrace(in harness: EncryptedSendHarness, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(try await harness.sentMessages().isEmpty, sourceLocation: sourceLocation)
        #expect(await harness.transcripts.amendments.isEmpty, sourceLocation: sourceLocation)
        #expect(harness.chatService.sentReactions[harness.accountID]?.isEmpty != false, sourceLocation: sourceLocation)
    }

    /// What the chat service of bob's account has on the message `m1` once it took in `decrypted`, by its reactions' sets.
    private func appliedByBob(_ decrypted: XMPPMessage, inRoom: Bool) async throws -> [[String]] {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let bobsAccount = Account(id: UUID(), jid: contact, isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(bobsAccount)
        let chat = Conversation(
            id: UUID(), accountID: bobsAccount.id, jid: inRoom ? room : account, type: inRoom ? .groupchat : .chat, isMuted: false, unreadCount: 0,
            encryptionEnabled: true, createdAt: Date()
        )
        await store.addConversation(chat)
        await transcripts.addMessage(encryptedMessage(in: chat, isEncrypted: true))
        let accountService = makeAccountService(store: store)
        try await accountService.loadAccounts()
        let chatService = ChatService(store: store, transcripts: transcripts, filterPipeline: MessageFilterPipeline())
        chatService.featureSource = FixedFeatureSource(roomFeatures: [XMPPNamespaces.mucNonAnonymous])
        chatService.setAccountService(accountService)
        try await chatService.loadConversations(for: bobsAccount.id)

        let sender = try #require(decrypted.from)
        await chatService.receiveEncryptedMessage(
            makeEncryptedStanza(from: sender, id: "x1", type: inRoom ? .groupchat : .chat),
            content: .decrypted(decrypted, sentTime: nil, isFromUntrustedDevice: false), origin: .live,
            roomAuthor: inRoom ? RoomAuthorIdentity(roomSupportsOccupantIDs: false, realJID: account) : nil, accountID: bobsAccount.id
        )

        return try await transcripts.fetchMessages(for: chat.id, before: nil, limit: 10).flatMap(\.reactions).map(\.emojis)
    }
}

/// What a reaction in the clear carries: no body and nothing of OMEMO.
private let clearShape = ["origin-id", "reactions", "store"]

/// The names of the elements in `element`, sorted.
private func names(in element: DuckoXMPP.XMLElement) -> [String] {
    element.children.compactMap { if case let .element(child) = $0 { child.name } else { nil } }.sorted()
}

/// A message by the contact that reactions name `m1`, or `m2` when it is not encrypted.
private func encryptedMessage(in chat: Conversation, isEncrypted: Bool) -> ChatMessage {
    let reference = isEncrypted ? "m1" : "m2"
    let isInRoom = chat.type == .groupchat
    return ChatMessage(
        id: UUID(), conversationID: chat.id, stanzaID: isInRoom ? "own-\(reference)" : reference, serverID: isInRoom ? reference : nil,
        fromJID: contact.description, body: "Lunch?", timestamp: Date(), isOutgoing: false, isDelivered: false, isEdited: false, type: chat.type.rawValue,
        isEncrypted: isEncrypted
    )
}

private extension EncryptedSendHarness {
    func chat(inRoom: Bool) -> Conversation? {
        chatService.openConversations.first { $0.jid == (inRoom ? room : contact) }
    }

    /// Reacts to a message stored for this, encrypted unless `toEncrypted` is false.
    func react(inRoom: Bool = false, toEncrypted: Bool = true, acceptsUnencrypted: Bool = true) async throws -> ChatService.ReactionToggle {
        if inRoom {
            await chatService.confirmJoin(of: room, accountID: accountID)
        }
        return try await react(in: #require(chat(inRoom: inRoom)), toEncrypted: toEncrypted, acceptsUnencrypted: acceptsUnencrypted)
    }

    func react(in chat: Conversation, toEncrypted: Bool, acceptsUnencrypted: Bool = true) async throws -> ChatService.ReactionToggle {
        let message = encryptedMessage(in: chat, isEncrypted: toEncrypted)
        await transcripts.addMessage(message)
        return try await chatService.toggleReaction("👍", on: message, in: chat, acceptsUnencrypted: acceptsUnencrypted, accountID: accountID)
    }

    func goesUnencrypted(inRoom: Bool) async -> Bool {
        if inRoom {
            await chatService.confirmJoin(of: room, accountID: accountID)
        }
        guard let chat = chat(inRoom: inRoom) else { return false }
        return await chatService.reactionsGoUnencrypted(in: chat, accountID: accountID)
    }

    /// Checks that a reaction throws an error that `isExpected`, sends and stores nothing, and is not announced as one that
    /// would go out in the clear.
    func expectNothingSent(
        inRoom: Bool, sourceLocation: SourceLocation = #_sourceLocation, isExpected: (ChatService.ChatServiceError) -> Bool
    ) async {
        do {
            _ = try await react(inRoom: inRoom)
            Issue.record("Sent the reaction", sourceLocation: sourceLocation)
        } catch let error as ChatService.ChatServiceError {
            #expect(isExpected(error), "Threw \(error)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("Threw \(error)", sourceLocation: sourceLocation)
        }
        #expect(await transport.sentBytes.allSatisfy { !String(decoding: $0, as: UTF8.self).hasPrefix("<message") }, sourceLocation: sourceLocation)
        #expect(await transcripts.amendments.isEmpty, sourceLocation: sourceLocation)
        #expect(await !goesUnencrypted(inRoom: inRoom), sourceLocation: sourceLocation)
    }

    /// Has the user distrust the device `deviceID` of `owner`. Without `savesRow`, the store keeps it as trusted.
    func distrust(_ deviceID: UInt32, of owner: BareJID = contact, savesRow: Bool = true) async throws {
        try await omemoStore.saveTrust(OMEMOTrust(
            accountJID: testJIDString, peerJID: owner.description, deviceID: deviceID, fingerprint: "", trustLevel: savesRow ? .untrusted : .trusted
        ))
        guard !savesRow else { return }
        await omemoStore.setFailing(.saveTrust)
        await omemoStore.setFailing(.markTrust)
        await #expect(throws: (any Error).self) {
            try await omemoService.untrustDevice(accountID: accountID, peerJID: owner.description, deviceID: deviceID)
        }
    }

    func omemoModule() async throws -> OMEMOModule {
        try #require(await accountService.connectedClient(for: accountID)?.module(ofType: OMEMOModule.self))
    }

    func legacyDevicesOfContact() async throws -> [UInt32] {
        try await omemoModule().state.withLock { $0.deviceLists[.legacy]?[contact] ?? [] }
    }

    /// Has the contact's lists hold these devices, as after a notification.
    func list(omemo2: [UInt32], legacy: [UInt32]) async throws {
        try await omemoModule().state.withLock {
            $0.deviceLists[.omemo2, default: [:]][contact] = omemo2
            $0.deviceLists[.legacy, default: [:]][contact] = legacy
        }
    }

    /// Empties the account's own OMEMO 2 list, as after another device overwrote it, once this device's setup is done with it.
    func dropOwnOMEMO2List() async throws {
        let module = try await omemoModule()
        try await eventually { module.state.withLock { !$0.attemptInFlight && $0.deviceLists[.omemo2]?[account]?.contains(100) == true } }
        module.state.withLock { $0.deviceLists[.omemo2, default: [:]][account] = [] }
    }

    /// Runs `action` once a reaction's recipients and their trusted devices are known, as the account's own are looked up.
    func duringLookup(_ action: @escaping @MainActor @Sendable () async throws -> Void) async {
        await omemoStore.setBeforeDeviceLoad(of: testJIDString) { await perform(action) }
    }

    /// Runs `action` once a reaction is decided to go out, as the encryption looks up the account's own devices again.
    func afterDecision(_ action: @escaping @MainActor @Sendable () async throws -> Void) async {
        await omemoStore.setBeforeDeviceLoad(of: testJIDString) {
            if await chatService.sentReactions[accountID]?.isEmpty == false {
                await perform(action)
            } else {
                await afterDecision(action)
            }
        }
    }

    private func perform(_ action: @MainActor () async throws -> Void) async {
        await #expect(throws: Never.self) { try await action() }
    }

    func sentMessages() async throws -> [DuckoXMPP.XMLElement] {
        try await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasPrefix("<message") }.map(parsed)
    }

    func close() async {
        await accountService.disconnect(accountID: accountID)
    }
}
