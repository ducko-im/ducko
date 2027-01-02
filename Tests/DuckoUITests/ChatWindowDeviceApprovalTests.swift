import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// What a tab holds while the user decides about devices, and what goes out after that.
@MainActor
struct ChatWindowDeviceApprovalTests {
    private typealias Harness = DeviceApprovalHarness

    // MARK: - Messages

    @Test func `a held message goes out once, with what was typed meanwhile, after the last decision`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200, 201]])
        let state = try harness.tab()
        let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
        await harness.chat.store.installFetchConversationsGate(entered: entered, release: release)

        let submission = state.submit("Hello")
        await entered.wait()
        state.draftText = "More"
        await release.signal()
        await submission.value

        #expect(state.shownDeviceApproval?.rows.map(\.device.deviceID) == [200, 201])
        #expect(try state.deviceApproval?.rows.map(\.device.fingerprint) == [200, 201].map { try harness.server.fingerprint(of: $0, ownedBy: Harness.bob) })
        #expect(state.draftText == "Hello\nMore")
        #expect(state.lastSendError == nil)
        #expect(!state.isSubmitting)

        try await harness.decide(true, about: 200)
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        state.draftText = "Hello\nMore?"

        try await harness.decide(false, about: 201)
        try await eventually { await harness.storedBodies() == ["Hello\nMore?"] && !state.isSubmitting }
        #expect(await harness.sent() == ["200"])
        #expect(state.deviceApproval == nil)
        #expect(state.draftText.isEmpty)
        await harness.close()
    }

    @Test func `Return has nothing to send while a held message goes out by itself`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        #expect(state.canSubmit)
        await harness.server.transport.blockSends { $0.hasPrefix("<message") }

        // The second press is for the decision the first one is still storing.
        let row = try #require(state.deviceApproval?.rows.first)
        async let first: Void = state.decide(true, about: [row])
        async let second: Void = state.decide(true, about: [row])
        _ = await (first, second)
        await harness.server.transport.waitForBlockedSend()
        state.draftText = "Next"

        #expect(!state.canSubmit)
        await harness.server.transport.releaseBlockedSends()
        try await eventually { state.canSubmit }
        try await harness.settle()
        #expect(await harness.sent() == ["200"])
        #expect(state.draftText == "Next")
        await harness.close()
    }

    @Test func `a held reply goes out as a reply`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        try await state.startReply(to: harness.ownMessage())
        await state.submit("Yes").value

        try await harness.decide(true, about: 200)

        try await eventually { await harness.storedBodies().count == 1 && !state.isSubmitting }
        #expect(await harness.chat.transcripts.messages.last?.replyToID == "m1")
        #expect(state.replyingTo == nil)
        await harness.close()
    }

    @Test func `a message to a contact whose devices were refused before offers to review them, and goes out once one is trusted`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        try await harness.trust(200, of: Harness.bob)
        try await harness.refuse(200, of: Harness.bob)

        await state.submit("Hello").value
        let approval = try #require(state.shownDeviceApproval)
        #expect(approval.rows.isEmpty)
        #expect(approval.message(contactName: "Bob") == "Not sent: you trust none of Bob's devices.")
        #expect(state.draftText == "Hello")

        // In the sheet, where the decision can still be taken back.
        state.isShowingDeviceFingerprints = true
        try await harness.trust(200, of: Harness.bob)
        #expect(state.sendsOnFingerprintSheetClose)
        try await harness.refuse(200, of: Harness.bob)
        #expect(!state.sendsOnFingerprintSheetClose)
        try await harness.trust(200, of: Harness.bob)
        try await harness.settle()
        #expect(await harness.sent().isEmpty)

        state.isShowingDeviceFingerprints = false
        try await eventually { await harness.sent() == ["200"] }
        await harness.close()
    }

    @Test func `all devices refused in the bar keep the message`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200, 201]])
        let state = try harness.tab()
        await state.submit("Hello").value

        try await harness.decide(false, about: 200)
        try await harness.decide(false, about: 201)
        try await harness.settle()

        #expect(state.shownDeviceApproval?.message(contactName: "Bob") == "Not sent: you trust none of Bob's devices.")
        #expect(state.draftText == "Hello")
        #expect(await harness.sent().isEmpty)
        await harness.close()
    }

    @Test func `a decision that cannot be stored says why in its row and sends nothing`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        await harness.server.store.setFailing(.saveTrust)

        try await harness.decide(true, about: 200)
        try await harness.settle()
        #expect(state.deviceApproval?.rows.first?.problem != nil)
        #expect(state.deviceApproval?.undecidedRows.count == 1)
        #expect(await harness.sent().isEmpty)

        await harness.server.store.setFailing(.saveTrust, false)
        try await harness.decide(true, about: 200)
        try await eventually { await harness.sent() == ["200"] }
        await harness.close()
    }

    /// The approval is for the key the user saw, so it fails once another one is in use.
    @Test func `a key that changed after it was shown is not trusted, and the row shows the new one`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        let shown = try #require(state.deviceApproval?.rows.first?.device.fingerprint)
        try harness.server.replaceKey(of: 200, ownedBy: Harness.bob)
        let changed = try harness.server.fingerprint(of: 200, ownedBy: Harness.bob)
        let bob = try #require(BareJID.parse(Harness.bob))
        let trustGuard = harness.environment.omemoService.trustGuard(forAccountJID: Harness.alice)
        try #require(trustGuard.prepareGrant(peer: bob, deviceID: 200, fingerprint: changed) != nil)

        try await harness.decide(true, about: 200)
        try await harness.settle()
        let row = try #require(state.deviceApproval?.rows.first)
        #expect(row.device.fingerprint == changed && changed != shown)
        #expect(row.problem != nil)
        #expect(row.isApproved == nil)
        #expect(await harness.sent().isEmpty)

        try await harness.decide(true, about: 200)
        try await eventually { await harness.sent() == ["200"] }
        await harness.close()
    }

    @Test func `a dismissed message stays in the field whatever is decided, and is held again when it is sent again`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200, 201]])
        let state = try harness.tab()
        await state.submit("Hello").value
        state.endDeviceApproval()
        try await harness.trust(200, of: Harness.bob)
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        #expect(state.draftText == "Hello")

        await state.submit(state.trimmedDraft).value
        #expect(state.deviceApproval?.rows.map(\.device.deviceID) == [201])
        try await harness.decide(true, about: 201)
        try await eventually { await harness.sent() == ["200 201"] }
        await harness.close()
    }

    @Test func `a repeat without a connection fails with the reason and keeps the text`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        await harness.environment.accountService.disconnect(accountID: harness.chat.accountID)

        try await harness.decide(true, about: 200)

        try await eventually { state.lastSendError != nil && !state.isSubmitting }
        #expect(state.draftText == "Hello")
        #expect(state.deviceApproval == nil)
        await harness.close()
    }

    @Test func `another encrypted action ends what is held`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200, 201]])
        let state = try harness.tab()
        try await harness.trust(200, of: Harness.bob)
        let message = try await harness.ownMessage()
        await state.submit("Hello").value
        try #require(state.deviceApproval != nil)

        await state.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        #expect(state.deviceApproval == nil)
        try await harness.trust(201, of: Harness.bob)
        try await harness.settle()

        #expect(await harness.sent() == ["200"])
        #expect(state.draftText == "Hello")
        await harness.close()
    }

    @Test func `two devices of different owners with one ID are decided apart, under the owners' headings`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200], Harness.alice: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        let approval = try #require(state.deviceApproval)
        #expect(state.deviceGroups(of: approval).map(\.heading) == ["\(state.displayName)'s Devices", "Your Other Devices"])

        try await harness.decide(true, about: 200, of: Harness.alice)
        try await harness.settle()
        #expect(state.deviceApproval?.undecidedRows.map(\.device.peerJID) == [Harness.bob])
        #expect(state.deviceApproval?.hasApprovedDevice == false)
        #expect(await harness.sent().isEmpty)

        try await harness.decide(true, about: 200, of: Harness.bob)
        try await eventually { await harness.sent() == ["200 200"] }
        await harness.close()
    }

    // MARK: - Encryption Switched Elsewhere

    /// As with `ducko`, which the app hears nothing of.
    @Test func `encryption switched off in the store while a message is held sends nothing`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        try await harness.chat.store.updateConversation(harness.chat.conversationID) { $0.encryptionEnabled = false }
        #expect(state.shownDeviceApproval != nil)

        try await harness.decide(true, about: 200)

        try await eventually { state.deviceApproval == nil }
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        #expect(state.draftText == "Hello")
        await harness.close()
    }

    @Test func `a chat that cannot be read again sends nothing and says why`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        await harness.chat.store.setFetchConversationsError(MockPersistenceStore.RosterFailure.injected)

        try await harness.decide(true, about: 200)

        try await eventually { state.lastSendError != nil }
        #expect(await harness.sent().isEmpty)
        #expect(state.draftText == "Hello")
        await harness.close()
    }

    @Test func `encryption switched on in the store before a message shows the bar`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]], encryptionEnabled: false)
        let state = try harness.tab()
        try await harness.chat.store.updateConversation(harness.chat.conversationID) { $0.encryptionEnabled = true }
        #expect(state.liveConversation?.encryptionEnabled == false)

        await state.submit("Hello").value

        #expect(state.shownDeviceApproval?.rows.count == 1)
        await harness.close()
    }

    // MARK: - Encryption Switched in the Chat

    private func setEncryption(_ isEnabled: Bool, in harness: DeviceApprovalHarness) async throws {
        try await harness.environment.chatService.setEncryptionEnabled(isEnabled, for: harness.chat.conversationID, accountID: harness.chat.accountID)
    }

    @Test func `a decision after encryption was switched off in the chat sends nothing`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        try await setEncryption(false, in: harness)
        #expect(state.shownDeviceApproval == nil)

        try await harness.trust(200, of: Harness.bob)

        try await eventually { state.deviceApproval == nil }
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        #expect(state.draftText == "Hello")
        await harness.close()
    }

    @Test func `encryption switched off and on again shows the bar again and sends nothing by itself`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        try await setEncryption(false, in: harness)

        try await setEncryption(true, in: harness)
        try await harness.settle()

        #expect(state.shownDeviceApproval?.rows.count == 1)
        #expect(await harness.sent().isEmpty)
        try await harness.decide(true, about: 200)
        try await eventually { await harness.sent() == ["200"] }
        await harness.close()
    }

    @Test func `a held edit of an encrypted message keeps its bar with encryption switched off, and goes out encrypted`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        try await state.startEdit(of: harness.ownMessage())
        state.editText = "Dinner?"
        await state.saveEdit()

        try await setEncryption(false, in: harness)
        #expect(state.shownDeviceApproval?.rows.count == 1)
        try await harness.decide(true, about: 200)

        try await eventually { await harness.sent() == ["200"] }
        await harness.close()
    }

    // MARK: - Files

    private func uploads(to web: LoopbackHTTPServer) -> Int {
        web.requests.count { $0.hasPrefix("PUT") }
    }

    private func sentFiles(_ harness: DeviceApprovalHarness) async -> [String] {
        await harness.chat.transcripts.messages.flatMap(\.attachments).compactMap(\.fileName)
    }

    @Test func `files and their text are held together before anything is uploaded, and go out in order`() async throws {
        try await Harness.withFiles(["a.txt", "b.txt"], devices: [Harness.bob: [200]]) { harness, web, files in
            let state = try harness.tab()
            files.forEach(state.addAttachment)
            await state.submit("Both").value

            #expect(state.pendingAttachments.map(\.url) == files)
            #expect(state.draftText == "Both")
            #expect(state.sendingTransfers.isEmpty)
            #expect(uploads(to: web) == 0)

            try await harness.decide(true, about: 200)
            try await eventually { await harness.sent().count == 3 && !state.isSubmitting }
            #expect(await sentFiles(harness) == ["a.txt", "b.txt"])
            #expect(await harness.chat.transcripts.messages.last?.body == "Both")
            #expect(await harness.sent() == ["200", "200", "200"])
            #expect(state.pendingAttachments.isEmpty && state.draftText.isEmpty)
        }
    }

    @Test func `a device that appears while the first file goes out holds the second one and the text`() async throws {
        try await Harness.withFiles(["a.txt", "b.txt"], devices: [Harness.bob: [200]]) { harness, web, files in
            let state = try harness.tab()
            try await harness.trust(200, of: Harness.bob)
            files.forEach(state.addAttachment)
            await harness.server.transport.blockSends { $0.hasPrefix("<message") }
            let submission = state.submit("Both")
            await harness.server.transport.waitForBlockedSend()
            try await harness.listDevices([200, 201], of: Harness.bob)
            await harness.server.transport.releaseBlockedSends()
            await submission.value

            #expect(await sentFiles(harness) == ["a.txt"])
            #expect(state.pendingAttachments.map(\.fileName) == ["b.txt"])
            #expect(state.draftText == "Both")
            #expect(uploads(to: web) == 1)

            try await harness.decide(false, about: 201)
            try await eventually { await harness.sent() == ["200", "200", "200"] && !state.isSubmitting }
            #expect(await sentFiles(harness) == ["a.txt", "b.txt"])
        }
    }

    @Test func `files sent directly are not held, and only the text beside them waits`() async throws {
        try await Harness.withFiles(["a.txt"], devices: [Harness.bob: [200]]) { harness, _, files in
            let state = try harness.tab()
            files.forEach(state.addAttachment)
            state.sendsAttachmentsDirectly = true
            await state.submit("Hello").value

            #expect(state.pendingAttachments.isEmpty)
            #expect(await harness.chat.transcripts.messages.count == 1)
            #expect(state.deviceApproval != nil)

            try await harness.decide(true, about: 200)
            try await eventually { await harness.sent() == ["200"] && !state.isSubmitting }
            #expect(await harness.chat.transcripts.messages.count == 2)
        }
    }

    @Test func `a held Retry uploads its file again in its bubble, and Remove ends the wait`() async throws {
        try await Harness.withFiles(["a.txt"], devices: [Harness.bob: [200, 201]]) { harness, web, files in
            let state = try harness.tab()
            let id = try await harness.failedUpload(of: files[0])

            await state.retryTransfer(id: id)
            #expect(state.deviceApproval?.rows.count == 2)
            #expect(uploads(to: web) == 0)
            try await harness.decide(true, about: 200)
            try await harness.decide(false, about: 201)
            try await eventually { await harness.sent() == ["200"] }
            #expect(uploads(to: web) == 1)

            try await harness.listDevices([200, 201, 202], of: Harness.bob)
            let removed = try await harness.failedUpload(of: files[0])
            await state.retryTransfer(id: removed)
            try #require(state.deviceApproval != nil)
            state.removeTransfer(id: removed)
            #expect(state.deviceApproval == nil)
        }
    }

    @Test func `a file sent by Return after one approval in a room leaves the next draft alone`() async throws {
        let devices: [String: [UInt32]] = [Harness.bob: [200], Harness.carol: [300]]
        try await Harness.withFiles(["a.txt"], in: Harness.room, devices: devices) { harness, _, files in
            let state = try harness.tab(Harness.room)
            files.forEach(state.addAttachment)
            await state.submit("").value
            #expect(state.pendingAttachments.count == 1)
            try await harness.decide(true, about: 200, of: Harness.bob, in: Harness.room)
            try await harness.settle()
            #expect(await harness.sent().isEmpty)

            await state.submit("").value
            #expect(await harness.sent() == ["200"])
            state.draftText = "Not yet"
            try await harness.trust(300, of: Harness.carol)
            try await harness.settle()

            #expect(await harness.sent() == ["200"])
            #expect(state.draftText == "Not yet")
        }
    }

    // MARK: - Changes

    @Test func `a held edit is saved with its text once a device is trusted`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        try await state.startEdit(of: harness.ownMessage())
        state.editText = "Dinner?"

        await state.saveEdit()
        #expect(state.editError == nil)
        #expect(state.shownDeviceApproval?.rows.count == 1)
        #expect(await harness.sent().isEmpty)

        try await harness.decide(true, about: 200)
        try await eventually { state.editingMessage == nil }
        #expect(await harness.sent() == ["200"])
        await harness.close()
    }

    /// The moment the edit is replaced, by one of another message or a new one of the same.
    enum Replacement: CaseIterable {
        case whileItIsSent, whileHeld, whileTheRepeatReadsTheChat
    }

    @Test(arguments: Replacement.allCases, [false, true])
    func `an edit that replaced a held one is never saved by itself`(_ moment: Replacement, ofTheSameMessage: Bool) async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        let first = try await harness.ownMessage()
        let second = try await ofTheSameMessage ? first : harness.ownMessage("Supper", id: "m2")
        func replaceEdit() {
            state.startEdit(of: second)
            state.editText = "Not yet"
        }
        state.startEdit(of: first)
        state.editText = "Dinner?"

        switch moment {
        case .whileItIsSent:
            await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) }
            let save = Task { await state.saveEdit() }
            await harness.server.transport.waitForBlockedSend()
            replaceEdit()
            await harness.server.transport.releaseBlockedSends()
            await save.value
            #expect(state.deviceApproval == nil)
            try await harness.trust(200, of: Harness.bob)
        case .whileHeld:
            await state.saveEdit()
            replaceEdit()
            #expect(state.deviceApproval == nil)
            try await harness.trust(200, of: Harness.bob)
        case .whileTheRepeatReadsTheChat:
            await state.saveEdit()
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.chat.store.installFetchConversationsGate(entered: entered, release: release)
            try await harness.trust(200, of: Harness.bob)
            await entered.wait()
            replaceEdit()
            await release.signal()
        }
        try await harness.settle()

        #expect(await harness.sent().isEmpty)
        #expect(state.editText == "Not yet")
        await harness.close()
    }

    /// What the user has on the message from another device by the time the last decision is made.
    enum ReactionElsewhere: CaseIterable {
        case none, anotherEmoji, theSameEmoji
        /// It has arrived, and is stored only while the repeat is at work.
        case theSameEmojiOnItsWay
    }

    @Test(arguments: ReactionElsewhere.allCases)
    func `a held reaction goes out, unless the message got that emoji from another device`(_ elsewhere: ReactionElsewhere) async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        let chatService = harness.environment.chatService
        let message = try await harness.ownMessage()
        func react(with emoji: String) async throws {
            let other = MessageReaction(reactor: Reactor(isOwn: true, address: Harness.alice), emojis: [emoji], timestamp: Date())
            try await chatService.store(other, onMessage: message.id, in: message.conversationID)
        }
        await state.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        #expect(state.deviceApproval?.rows.count == 1)
        let turn = AsyncSemaphore()
        switch elsewhere {
        case .none: break
        case .anotherEmoji: try await react(with: "🎉")
        case .theSameEmoji: try await react(with: "👍")
        case .theSameEmojiOnItsWay:
            try harness.queueArrival {
                await turn.wait()
                try await react(with: "👍")
            }
        }

        try await harness.decide(true, about: 200)
        try await harness.settle()
        await turn.signal()
        try await eventually { state.deviceApproval == nil }

        let isRepeated = elsewhere == .none || elsewhere == .anotherEmoji
        if isRepeated {
            try await eventually { await harness.sent() == ["200"] }
        } else {
            try await harness.settle()
            #expect(await harness.sent().isEmpty)
        }
        let emojis = elsewhere == .anotherEmoji ? ["👍", "🎉"] : ["👍"]
        try await eventually {
            let stored = await chatService.fetchMessages(withIDs: [message.id], in: message.conversationID)
            return stored[message.id]?.ownReactionKeys == Set(emojis.map(ReactionEmoji.key(of:)))
        }
        await harness.close()
    }

    /// The reaction could then go out in the clear, since the message itself is not encrypted.
    @Test func `a held reaction does not go out once encryption is switched off while it waits for what arrives`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        try await state.toggleReaction("👍", on: harness.ownMessage(isEncrypted: false), acceptsUnencrypted: false)
        try #require(state.deviceApproval?.rows.count == 1)
        let turn = AsyncSemaphore()
        try harness.queueArrival { await turn.wait() }

        try await harness.decide(true, about: 200)
        try await harness.settle()
        try #require(state.deviceApproval != nil)
        try await harness.chat.store.updateConversation(harness.chat.conversationID) { $0.encryptionEnabled = false }
        await turn.signal()

        try await eventually { state.deviceApproval == nil }
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        await harness.close()
    }

    /// Bob's one device reads legacy OMEMO alone, which has no place for a reaction.
    @Test func `a held reaction that turns out to need the clear is held back with today's notice`() async throws {
        let transport = MockTransport()
        await replyWithLegacyOMEMODevice(of: Harness.bob, on: transport)
        let store = MockOMEMOStore()
        let fingerprint = "05" + String(repeating: "ab", count: 32)
        try await store.saveTrust(OMEMOTrust(accountJID: Harness.alice, peerJID: Harness.bob, deviceID: 201, fingerprint: fingerprint, trustLevel: .undecided))
        let pep = PEPModule()
        let fixture = try await ChatWindowFixture.make(
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule(), pep, OMEMOModule(pepModule: pep)]),
            omemoStore: store, trustOnFirstUse: false
        )
        let state = fixture.windowState
        try await MockServerSession(transport: transport).connect(fixture.environment, accountID: fixture.accountID)
        let message = ChatMessage(
            id: UUID(), conversationID: fixture.conversationID, stanzaID: "m1", fromJID: Harness.bob, body: "Lunch?", timestamp: Date(),
            isOutgoing: false, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true
        )
        await fixture.transcripts.addMessage(message)
        fixture.environment.omemoService.onTrustDecision = { state.noteTrustDecision(accountID: $0, peerJID: $1, deviceID: $2, isApproved: $3) }
        await state.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        let row = try #require(state.shownDeviceApproval?.rows.first)

        await state.decide(true, about: [row])

        try await eventually { state.lastSendError == ChatService.ChatServiceError.reactionNotEncrypted.localizedDescription }
        #expect(state.deviceApproval == nil)
        #expect(await !transport.sentBytes.contains { String(decoding: $0, as: UTF8.self).contains("<reactions") })
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `a held retraction goes out, and one that fails otherwise says why over the composer`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        let message = try await harness.ownMessage()
        await state.retractMessage(message)
        #expect(state.deviceApproval?.rows.count == 1)
        #expect(state.lastSendError == nil)

        try await harness.decide(true, about: 200)
        try await eventually { await harness.sent() == ["200"] }

        let next = try await harness.ownMessage("Supper?", id: "m2")
        await harness.environment.accountService.disconnect(accountID: harness.chat.accountID)
        await state.retractMessage(next)
        #expect(state.lastSendError != nil)
        await harness.close()
    }

    /// With `isOnItsWay`, the other device's retraction has arrived, and is stored only while the repeat is at work.
    @Test(arguments: [false, true])
    func `a held retraction that another device already made is not sent again`(isOnItsWay: Bool) async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        let message = try await harness.ownMessage()
        await state.retractMessage(message)
        try #require(state.deviceApproval?.rows.count == 1)
        let turn = AsyncSemaphore()
        try harness.queueArrival {
            await turn.wait()
            try await harness.environment.chatService.recordLocalRetraction(of: message, stanzaID: "m1", in: message.conversationID)
        }
        if !isOnItsWay {
            await turn.signal()
            try await eventually { await harness.chat.transcripts.amendments.count == 1 }
        }

        try await harness.decide(true, about: 200)
        if isOnItsWay {
            try await harness.settle()
            await turn.signal()
        }

        try await eventually { state.deviceApproval == nil }
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        #expect(state.lastSendError == nil)
        await harness.close()
    }

    @Test func `a change goes out without asking about a new device once one is trusted`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200, 201]], approved: [Harness.bob: [200]])
        let state = try harness.tab()

        try await state.retractMessage(harness.ownMessage())

        #expect(state.deviceApproval == nil)
        #expect(await harness.sent() == ["200"])
        await harness.close()
    }

    /// Both are ready, and each repeat reads the chat before it looks at what is held.
    @Test func `a repeat leaves alone what replaced the action it was for`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        let store = harness.chat.store
        try await state.retractMessage(harness.ownMessage())
        let (firstEntered, firstRelease) = (AsyncSemaphore(), AsyncSemaphore())
        await store.installFetchConversationsGate(entered: firstEntered, release: firstRelease)
        try await harness.trust(200, of: Harness.bob)
        await firstEntered.wait()

        state.draftText = "Hello"
        let refusal = try ChatService.ChatServiceError.undecidedDevices(
            conversationJID: #require(BareJID.parse(Harness.bob)), UndecidedDevices(devices: [], hasApprovedDevice: true, isFirstDecision: false, readerJIDs: [Harness.bob])
        )
        let (holdEntered, holdRelease) = (AsyncSemaphore(), AsyncSemaphore())
        await store.installFetchConversationsGate(entered: holdEntered, release: holdRelease)
        let action = state.beginEncryptedAction()
        let hold = Task { await state.holdForDecisions(.composer, refusedWith: refusal, startedAs: action) }
        await holdEntered.wait()
        let (secondEntered, secondRelease) = (AsyncSemaphore(), AsyncSemaphore())
        await store.installFetchConversationsGate(entered: secondEntered, release: secondRelease)
        await holdRelease.signal()
        #expect(await hold.value)
        await secondEntered.wait()

        await firstRelease.signal()
        try await harness.settle()
        #expect(state.deviceApproval != nil)
        #expect(await harness.sent().isEmpty)

        await secondRelease.signal()
        try await eventually { await harness.sent() == ["200"] }
        #expect(await harness.storedBodies() == ["Hello"])
        await harness.close()
    }
}
