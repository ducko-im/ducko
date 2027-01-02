import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCLI
@testable import DuckoCore
@testable import DuckoXMPP

/// What a session holds until the user has decided about the devices it printed, and what then becomes of it.
@MainActor
struct HeldSendREPLTests {
    private static let alice = "alice@example.com"
    private static let bob = "bob@example.com"
    private static let carol = "carol@example.com"
    private static let room = "room@conference.example.com"
    private static let heldLine = PlainFormatter().formatCommandResult(.sendHeld(jid: bob))
    private nonisolated static let alreadyDoneLine = "Dropped what was held for bob@example.com, since it is already done."
    private static let encryptionOffLine = "Dropped what was held for bob@example.com, since encryption is off now."

    /// A session with Trust On First Use off.
    private static func withSession(
        _ devices: [String: [UInt32]], messages: [ChatMessage] = [], inRoom members: [String] = [],
        _ body: (REPLContext, OMEMOServerFixture) async throws -> Void
    ) async throws {
        let server = try await OMEMOServerFixture(devices: devices, room: members.isEmpty ? nil : room, members: members)
        try await withBobsChat(messages: messages, omemoServer: server, trustOnFirstUse: false, formatter: PlainFormatter()) { context, _ in
            if !members.isEmpty {
                try await server.joinRoom(in: context.environment)
                let chat = try #require(context.environment.chatService.openConversations.first { $0.type == .groupchat })
                try await context.environment.chatService.setEncryptionEnabled(true, for: chat.id, accountID: context.accountID)
            }
            try await body(context, server)
        }
    }

    private static func display(_ deviceID: UInt32, of owner: String, _ server: OMEMOServerFixture) throws -> String {
        try OMEMODeviceInfo.formatFingerprint(server.fingerprint(of: deviceID, ownedBy: owner))
    }

    private static func trust(_ arguments: String, _ context: REPLContext) async -> [String] {
        await omemoTrustREPLLines(arguments, context: context, untrusting: false) + context.heldSends.sendDecided(context: context)
    }

    private static func untrust(_ arguments: String, _ context: REPLContext) async -> [String] {
        await omemoTrustREPLLines(arguments, context: context, untrusting: true) + context.heldSends.sendDecided(context: context)
    }

    /// Trusts bob's held device 7 while `arrival`, something from his side, is still being taken in. `body` runs before that
    /// goes on.
    private static func trustBob(
        _ context: REPLContext, whileArriving arrival: @escaping @MainActor () async throws -> Void = {}, _ body: () async throws -> Void = {}
    ) async throws -> [String] {
        let turn = AsyncSemaphore()
        _ = try context.environment.chatService.enqueueOperation(
            on: .arrivals(ArrivalPeer(accountID: context.accountID, jid: #require(BareJID.parse(bob)))), accountID: context.accountID
        ) {
            await turn.wait()
            try await arrival()
        }
        let trusting = Task { await trust(bob, context) }
        try await eventually {
            await context.environment.omemoService.deviceInfoList(for: bob, accountID: context.accountID).map(\.trustLevel) == [.trusted]
        }
        await leaveTimeForUnwantedWork()
        try await body()
        await turn.signal()
        return await trusting.value
    }

    /// As the app does, which shares the store.
    private static func switchEncryptionOffElsewhere(_ context: REPLContext) async throws {
        var stored = try await namedConversation(bob, context: context)
        stored.encryptionEnabled = false
        try await context.environment.store.upsertConversation(stored)
    }

    /// One that another device of the user's sent.
    private static func ownReaction(_ emoji: String, to message: ChatMessage) -> TranscriptAmendment {
        TranscriptAmendment(
            action: .react, targetMessageID: message.id, timestamp: Date(),
            reaction: MessageReaction(reactor: Reactor(isOwn: true, address: alice), emojis: [emoji], timestamp: Date())
        )
    }

    private static func bodies(_ context: REPLContext) async throws -> [String] {
        let chat = try await namedConversation(bob, context: context)
        return try await recentMessages(in: chat, context: context).filter(\.isOutgoing).map(\.body)
    }

    // MARK: - Messages

    @Test func `a message goes out once after the last decision, also about a device of the user's own, to the trusted devices alone`() async throws {
        try await Self.withSession([Self.bob: [7, 8], Self.alice: [101]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            let first = await Self.trust("\(Self.bob) 7", context)
            let second = await Self.untrust("\(Self.bob) 8", context)
            #expect(await server.sentRecipients().isEmpty)

            let last = await Self.trust("\(Self.alice) 101", context)

            let key = try Self.display(7, of: Self.bob, server)
            #expect(first == ["Trusted device 7 for bob@example.com: \(key)"])
            #expect(second == ["Untrusted device 8 for bob@example.com."])
            #expect(last.count == 2)
            #expect(last.last?.hasSuffix("-> bob@example.com: Hi") == true)
            #expect(await server.sentRecipients() == [[Self.alice: [101], Self.bob: [7]]])
            _ = await Self.trust("\(Self.bob) 7", context)
            #expect(await server.sentRecipients().count == 1)
        }
    }

    @Test func `another message in the chat lists the devices with their decisions again and is neither sent nor kept`() async throws {
        try await Self.withSession([Self.bob: [7, 8]], messages: [bobsChatMessage("m1", at: 0)]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            _ = await Self.trust("\(Self.bob) 7", context)

            let lines = await replyREPLLines("\(Self.bob) Yes", context: context)

            let keys = try [7, 8].map { try Self.display($0, of: Self.bob, server) }
            #expect(lines == [
                "error: Cannot send: an earlier send to bob@example.com is still held, and this one was not kept. Decide about the devices first.",
                "  7  \(keys[0])  [trusted]  OMEMO 2", "  8  \(keys[1])  [undecided]  OMEMO 2"
            ])
            _ = await Self.trust("\(Self.bob) 8", context)
            #expect(await server.sentRecipients().count == 1)
            #expect(try await Self.bodies(context) == ["Hi"])
        }
    }

    @Test func `trusting without a device trusts the printed undecided ones, and a device that is new since holds the message again`() async throws {
        try await Self.withSession([Self.bob: [7, 8]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            _ = await Self.untrust("\(Self.bob) 8", context)
            try server.setDevices([7, 8, 9], of: Self.bob)
            let module = try #require(await context.environment.accountService.connectedClient(for: context.accountID)?.module(ofType: OMEMOModule.self))
            _ = try await module.fetchListedDevices(of: #require(BareJID.parse(Self.bob)), forceRefresh: true)

            let lines = await Self.trust(Self.bob, context)

            #expect(try lines == [
                "Trusted device 7 for bob@example.com: \(Self.display(7, of: Self.bob, server))",
                "error: Cannot send: you have not decided yet which devices may read your messages. Decide about the devices first.",
                "  9  \(Self.display(9, of: Self.bob, server))  [undecided]  OMEMO 2", Self.heldLine
            ])
            #expect(await server.sentRecipients().isEmpty)
            _ = await Self.trust(Self.bob, context)
            #expect(await server.sentRecipients() == [[Self.bob: [7, 9]]])
        }
    }

    @Test func `with every device refused nothing goes out, and trusting one later sends nothing either`() async throws {
        try await Self.withSession([Self.bob: [7]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)

            let lines = await Self.untrust("\(Self.bob) 7", context)

            let key = try Self.display(7, of: Self.bob, server)
            #expect(lines == [
                "Untrusted device 7 for bob@example.com.",
                "error: Cannot send: none of the contact's devices is trusted. Trust one of them first.",
                "  7  \(key)  [untrusted]  OMEMO 2"
            ])
            #expect(await Self.trust("\(Self.bob) 7", context).count == 1)
            #expect(await server.sentRecipients().isEmpty)
        }
    }

    @Test func `in a room the devices stand under their members, and the room's address trusts them all`() async throws {
        try await Self.withSession([Self.bob: [7], Self.carol: [8]], inRoom: [Self.bob, Self.carol]) { context, server in
            await handleSendCommand("\(Self.room) Hi", context: context)
            await handleSendCommand("\(Self.room) Hi again", context: context)
            let chat = try await namedConversation(Self.room, context: context)
            let listed = await context.heldSends.run(in: chat.chatAddress, context: context, send: { ["sent"] })
            let first = await Self.trust("\(Self.bob) 7", context)
            #expect(await server.sentRecipients().isEmpty)

            let last = await Self.trust(Self.room, context)

            #expect(try listed.dropFirst() == [
                "bob@example.com:", "  7  \(Self.display(7, of: Self.bob, server))  [undecided]  OMEMO 2",
                "carol@example.com:", "  8  \(Self.display(8, of: Self.carol, server))  [undecided]  OMEMO 2"
            ])
            #expect(first.count == 1)
            #expect(try last.first == "Trusted device 8 for carol@example.com: \(Self.display(8, of: Self.carol, server))")
            #expect(last.last?.hasSuffix("-> \(Self.room): Hi") == true)
            #expect(await server.sentRecipients() == [[Self.bob: [7], Self.carol: [8]]])
        }
    }

    // MARK: - Keys

    @Test func `a device that publishes another key after it was printed gets nothing under that key`() async throws {
        try await Self.withSession([Self.bob: [7]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            let printed = try Self.display(7, of: Self.bob, server)
            try server.replaceKey(of: 7, ownedBy: Self.bob)

            let lines = await Self.trust(Self.bob, context)

            #expect(lines == ["Trusted device 7 for bob@example.com: \(printed)", "error: A device's key does not match the one stored for it"])
            #expect(await server.sentRecipients().isEmpty)
        }
    }

    @Test func `the key printed last for a device is the one trusted, whichever chat it was printed in`() async throws {
        try await Self.withSession([Self.bob: [7]], inRoom: [Self.bob]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            await handleSendCommand("\(Self.room) Hi", context: context)

            let lines = await Self.trust(Self.bob, context)

            #expect(try lines.first == "Trusted device 7 for bob@example.com: \(Self.display(7, of: Self.bob, server))")
            #expect(await server.sentRecipients() == [[Self.bob: [7]], [Self.bob: [7]]])
        }
    }

    @Test func `listing a contact's devices prints their keys anew for a later decision`() async throws {
        try await Self.withSession([Self.bob: [7]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            _ = await omemoDevicesREPLLines(Self.bob, context: context)

            let lines = await Self.trust(Self.bob, context)

            #expect(try lines.first == "Trusted device 7 for bob@example.com: \(Self.display(7, of: Self.bob, server))")
            #expect(await server.sentRecipients() == [[Self.bob: [7]]])
        }
    }

    /// As when the device itself wrote meanwhile under the new key.
    @Test func `a device held under another key than the printed one is printed again and trusted only then`() async throws {
        try await Self.withSession([Self.bob: [7]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            let trustGuard = context.environment.omemoService.trustGuard(forAccountJID: Self.alice)
            _ = try trustGuard.prepareGrant(
                peer: #require(BareJID.parse(Self.bob)), deviceID: 7, fingerprint: server.fingerprint(of: 7, ownedBy: Self.bob)
            )

            let refused = await Self.trust(Self.bob, context)
            #expect(await server.sentRecipients().isEmpty)
            let trusted = await Self.trust(Self.bob, context)

            let key = try Self.display(7, of: Self.bob, server)
            #expect(refused == ["error: The fingerprint does not match the key in use for this device", "  7  \(key)  [undecided]  OMEMO 2"])
            #expect(trusted.first == "Trusted device 7 for bob@example.com: \(key)")
            #expect(await server.sentRecipients() == [[Self.bob: [7]]])
        }
    }

    @Test func `a device decided about before a reset found another key needs a decision about that key, and keeps its versions`() async throws {
        try await Self.withSession([Self.bob: [7, 8]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            _ = await Self.trust("\(Self.bob) 7", context)
            try server.replaceKey(of: 7, ownedBy: Self.bob)
            await handleOMEMOResetREPLCommand("\(Self.bob) 7", context: context)

            _ = await Self.trust("\(Self.bob) 8", context)
            #expect(await server.sentRecipients().isEmpty)
            let chat = try await namedConversation(Self.bob, context: context)
            let listed = await context.heldSends.run(in: chat.chatAddress, context: context, send: { ["sent"] })
            _ = await Self.trust(Self.bob, context)

            let keys = try [7, 8].map { try Self.display($0, of: Self.bob, server) }
            #expect(listed.dropFirst() == ["  7  \(keys[0])  [untrusted]  OMEMO 2", "  8  \(keys[1])  [trusted]  OMEMO 2"])
            #expect(await server.sentRecipients() == [[Self.bob: [7, 8]]])
        }
    }

    /// Nobody can compare it with another one, so it never counts as the key already decided about.
    @Test func `a device printed with what is no key needs a decision each time`() async throws {
        try await Self.withSession([Self.bob: [7, 8]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            let unreadable = OMEMODeviceInfo(peerJID: Self.bob, deviceID: 7, fingerprint: "no key", trustLevel: .undecided, versions: [])
            context.heldSends.notePrinted([unreadable])
            _ = await Self.untrust("\(Self.bob) 7", context)
            context.heldSends.notePrinted([unreadable])

            _ = await Self.trust("\(Self.bob) 8", context)
            #expect(await server.sentRecipients().isEmpty)
            _ = await Self.untrust("\(Self.bob) 7", context)

            #expect(await server.sentRecipients() == [[Self.bob: [8]]])
        }
    }

    @Test func `verifying a printed device counts as a decision, and another fingerprint does not`() async throws {
        try await Self.withSession([Self.bob: [7]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)
            let printed = try Self.display(7, of: Self.bob, server)

            let refused = await omemoVerifyREPLLines("\(Self.bob) 7 00000000", context: context) + context.heldSends.sendDecided(context: context)
            #expect(await server.sentRecipients().isEmpty)
            await handleOMEMOVerifyREPLCommand("\(Self.bob) 7 \(printed)", context: context)

            #expect(refused.count == 1)
            #expect(await server.sentRecipients() == [[Self.bob: [7]]])
        }
    }

    // MARK: - Changes of a Message

    @Test func `a held edit changes the message it was for, not one sent since`() async throws {
        let message = bobsChatMessage("m1", at: 0, outgoing: true, encrypted: true)
        try await Self.withSession([Self.bob: [7]], messages: [message]) { context, server in
            let held = await editREPLLines("\(Self.bob) Dinner?", context: context)
            try await context.environment.transcripts.appendMessages([bobsChatMessage("m2", at: 1, outgoing: true, encrypted: true)])

            let lines = await Self.trust(Self.bob, context)

            #expect(held.last == Self.heldLine)
            #expect(lines.last == "Edited message: m1")
            #expect(await server.sentRecipients() == [[Self.bob: [7]]])
            #expect(try await Self.bodies(context) == ["Dinner?", "Hi"])
        }
    }

    /// Another device of the user's did it while it was held.
    @Test(arguments: [false, true])
    func `a held reaction or retraction that is done by then is not sent`(isRetraction: Bool) async throws {
        let message = bobsChatMessage("m1", at: 0, outgoing: true, encrypted: true)
        try await Self.withSession([Self.bob: [7]], messages: [message]) { context, server in
            let held = isRetraction ? await retractREPLLines(Self.bob, context: context) : await reactREPLLines("\(Self.bob) 👍", context: context)
            let amendment = isRetraction
                ? TranscriptAmendment(action: .retract, targetMessageID: message.id, timestamp: Date())
                : Self.ownReaction("👍", to: message)
            try await context.environment.transcripts.appendAmendment(amendment, conversationID: message.conversationID)

            let lines = await Self.trust(Self.bob, context)

            #expect(held.last == Self.heldLine)
            #expect(lines.last == Self.alreadyDoneLine)
            #expect(await server.sentRecipients().isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func `a held reaction or retraction goes out after the decision`(isRetraction: Bool) async throws {
        let message = bobsChatMessage("m1", at: 0, outgoing: true, encrypted: true)
        try await Self.withSession([Self.bob: [7]], messages: [message]) { context, server in
            _ = isRetraction ? await retractREPLLines(Self.bob, context: context) : await reactREPLLines("\(Self.bob) 👍", context: context)

            let lines = await Self.trust(Self.bob, context)

            #expect(lines.last == (isRetraction ? "Retracted message: m1" : "Added 👍 to message: m1"))
            #expect(await server.sentRecipients() == [[Self.bob: [7]]])
        }
    }

    /// The user's other device reacts while the decision is made, so its reaction is on its way to the chat by then.
    @Test(arguments: [("👍", alreadyDoneLine), ("🎉", "Added 👍 to message: m1")])
    func `a held reaction counts one that is just arriving, of its own emoji alone`(elsewhere: String, line: String) async throws {
        let message = bobsChatMessage("m1", at: 0, outgoing: true, encrypted: true)
        try await Self.withSession([Self.bob: [7]], messages: [message]) { context, server in
            _ = await reactREPLLines("\(Self.bob) 👍", context: context)

            let lines = try await Self.trustBob(context, whileArriving: {
                try await context.environment.transcripts.appendAmendment(Self.ownReaction(elsewhere, to: message), conversationID: message.conversationID)
            })

            #expect(lines.last == line)
            #expect(await server.sentRecipients().count == (elsewhere == "👍" ? 0 : 1))
        }
    }

    @Test func `a held retraction counts one that is just arriving`() async throws {
        let message = bobsChatMessage("m1", at: 0, outgoing: true, encrypted: true)
        try await Self.withSession([Self.bob: [7]], messages: [message]) { context, server in
            _ = await retractREPLLines(Self.bob, context: context)

            let lines = try await Self.trustBob(context, whileArriving: {
                try await context.environment.transcripts.appendAmendment(
                    TranscriptAmendment(action: .retract, targetMessageID: message.id, timestamp: Date()), conversationID: message.conversationID
                )
            })

            #expect(lines.last == Self.alreadyDoneLine)
            #expect(await server.sentRecipients().isEmpty)
        }
    }

    /// Legacy OMEMO carries no reactions, which the user has to know before one goes out.
    @Test func `a held reaction that would go out in the clear after the decision sends nothing and asks for another`() async throws {
        let transport = MockTransport()
        let key = try await publishLegacyDevice(201, of: Self.bob, on: transport)
        try await withBobsChat(
            messages: [bobsChatMessage("m1", at: 0, outgoing: true, encrypted: true)], isEncryptedForLegacyDevice: true, transport: transport,
            trustOnFirstUse: false, formatter: PlainFormatter()
        ) { context, _ in
            let sent = { await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasPrefix("<message") } }

            let held = await reactREPLLines("\(Self.bob) 👍", context: context)
            let lines = await Self.trust("\(Self.bob) 201", context)
            #expect(await sent().isEmpty)
            let again = await reactREPLLines("\(Self.bob) 👍", context: context)

            #expect(held.dropFirst() == ["  201  \(OMEMODeviceInfo.formatFingerprint(key))  [undecided]  legacy", Self.heldLine])
            #expect(lines == [
                "Trusted device 201 for bob@example.com: \(OMEMODeviceInfo.formatFingerprint(key))",
                PlainFormatter().formatError(ChatService.ChatServiceError.reactionNotEncrypted)
            ])
            #expect(again == ["Added 👍 to message: m1 (not encrypted)"])
            #expect(await sent().map(OMEMOServerFixture.recipients(ofMessage:)) == [nil])
        }
    }

    // MARK: - Files

    @Test func `a held file is uploaded only after the decision, and its refused attempt leaves no row of its own`() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString).txt")
        try Data("secret".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await Self.withSession([Self.bob: [7]]) { context, server in
            // Nothing listens there, so the upload itself fails.
            await server.transport.grantUploads(to: "http://127.0.0.1:9/file.txt")
            let slotRequests = { await server.transport.sentBytes.count { String(decoding: $0, as: UTF8.self).contains("<request") } }

            await handleSendFileREPLCommand("\(Self.bob) \(file.path)", context: context, currentRoom: nil)
            #expect(await slotRequests() == 0)
            _ = await Self.trust(Self.bob, context)

            #expect(await slotRequests() == 1)
            #expect(context.environment.fileTransferService.activeTransfers.count == 1)
            await handleSendFileREPLCommand("\(Self.bob) \(file.path)", context: context, currentRoom: nil)
            #expect(context.environment.fileTransferService.activeTransfers.count == 2)
        }
    }

    /// Encryption was checked in the chat with Bob, and the room has none.
    @Test func `a held file goes to the chat it was held for, also when a room at the same address comes first by then`() async throws {
        try await withTemporaryDirectory { directory in
            let file = directory.appending(path: "held.txt")
            try Data("secret".utf8).write(to: file)
            try await Self.withSession([Self.bob: [7]]) { context, server in
                // Nothing listens there, so the upload itself fails.
                await server.transport.grantUploads(to: "http://127.0.0.1:9/file.txt")
                let chat = try await namedConversation(Self.bob, context: context)
                await handleSendFileREPLCommand("\(Self.bob) \(file.path)", context: context, currentRoom: nil)

                let store = context.environment.store
                try await store.deleteConversation(chat.id)
                try await store.upsertConversation(Conversation(
                    id: UUID(), accountID: context.accountID, jid: chat.jid, type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
                ))
                try await store.upsertConversation(chat)
                try #require(await namedConversation(Self.bob, context: context).type == .groupchat)
                _ = await Self.trust(Self.bob, context)

                #expect(context.environment.fileTransferService.activeTransfers.map(\.conversationID) == [chat.id])
            }
        }
    }

    // MARK: - Encryption Switched Off

    @Test func `switching encryption off drops what is held and says so`() async throws {
        try await Self.withSession([Self.bob: [7]]) { context, server in
            await handleSendCommand("\(Self.bob) Hi", context: context)

            let lines = await encryptREPLLines("\(Self.bob) off", context: context)
            let trusted = await Self.trust("\(Self.bob) 7", context)

            #expect(lines == ["Encryption disabled for bob@example.com.", Self.encryptionOffLine])
            #expect(trusted.count == 1)
            #expect(await encryptREPLLines("\(Self.bob) off", context: context).count == 1)
            #expect(await server.sentRecipients().isEmpty)
        }
    }

    /// An encrypted message's edit stays encrypted, so that still goes out.
    @Test(arguments: [false, true])
    func `with encryption switched off elsewhere a held message is dropped, and an encrypted message's edit goes out encrypted`(isEdit: Bool) async throws {
        let message = bobsChatMessage("m1", at: 0, outgoing: true, encrypted: true)
        try await Self.withSession([Self.bob: [7]], messages: [message]) { context, server in
            if isEdit {
                _ = await editREPLLines("\(Self.bob) Dinner?", context: context)
            } else {
                await handleSendCommand("\(Self.bob) Hi", context: context)
            }
            try await Self.switchEncryptionOffElsewhere(context)

            let lines = await Self.trust(Self.bob, context)

            #expect(lines.last == (isEdit ? "Edited message: m1" : Self.encryptionOffLine))
            #expect(await server.sentRecipients() == (isEdit ? [[Self.bob: [7]]] : []))
        }
    }

    /// Nothing but the chat's encryption keeps a change of an unencrypted message from going out in the clear.
    @Test(arguments: [false, true])
    func `a held change of an unencrypted message is dropped when encryption goes off while it waits for what is arriving`(isEdit: Bool) async throws {
        try await Self.withSession([Self.bob: [7]], messages: [bobsChatMessage("m1", at: 0, outgoing: true)]) { context, server in
            let held = isEdit ? await editREPLLines("\(Self.bob) Dinner?", context: context) : await reactREPLLines("\(Self.bob) 👍", context: context)

            let lines = try await Self.trustBob(context) { try await Self.switchEncryptionOffElsewhere(context) }

            #expect(held.last == Self.heldLine)
            #expect(lines.last == Self.encryptionOffLine)
            #expect(await server.sentRecipients().isEmpty)
        }
    }
}
