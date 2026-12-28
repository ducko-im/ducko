import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// The message that stands for a call in its chat, over real transcript files.
@MainActor
struct CallRecordTests {
    @Test
    func `a call is one message that keeps its id and place from start to end`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            let device = harness.device
            try await device.call()
            await harness.finishWriting()
            let placed = try await harness.callRow()
            #expect(placed.isOutgoing)
            #expect(placed.fromJID == "bob@example.com")
            #expect(placed.stanzaID == nil)
            #expect(placed.body == "Audio call")
            #expect(device.service.call(messageID: placed.id)?.callID == "own-1")

            try await device.connectCall("own-1")
            await harness.finishWriting()
            #expect(try await harness.outcome() == .answered)
            await device.pass(.seconds(30))
            let text = try await harness.receiveText("Hi")
            await device.pass(.seconds(724))
            try device.service.hangUp(#require(device.current?.id))
            await harness.finishWriting()

            #expect(try await harness.rows().map(\.id) == [placed.id, text])
            let ended = try await harness.callRow()
            #expect(ended.timestamp == placed.timestamp)
            #expect(ended.call == CallRecord(callID: "own-1", outcome: .answered, length: 754))
            #expect(ended.body == "Audio call, 12:34")
        }
    }

    /// The archive and the user's other devices only hear of the audio call that was proposed.
    @Test
    func `a call that gets a picture reads as a video call at once, and an archive that knows only the proposal changes nothing`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            let device = harness.device
            await device.hear(.propose([.audio]), "in")
            try await device.connectCall("in")
            await harness.finishWriting()
            #expect(try await harness.callRow().body == "Audio call")

            try await device.hearJingle("content-add", "in", JingleXML.bundle("0", "1") + CallXML.video())
            device.media?.receiveFrame()
            await harness.finishWriting()
            #expect(try await harness.callRow().call == CallRecord(callID: "in", media: [.audio, .video], outcome: .answered))

            await device.pass(.seconds(60))
            try device.service.hangUp(#require(device.current?.id))
            await harness.finishWriting()
            await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(70)), harness.fromBob(.finish(CallEndReason(.success)), age: .seconds(1))])
            #expect(try await harness.callRow().body == "Video call, 1:00")
        }
    }

    @Test(arguments: [(CallMessage.Action.retract(CallEndReason(.cancel)), "Missed video call"), (.proceed, "Video call, answered on another device")])
    func `a proposal with video reads as a video call wherever it ends`(action: CallMessage.Action, body: String) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            await harness.device.hear(.propose([.audio, .video]), "in")

            if case .proceed = action { await harness.device.overhear(action, "in") } else { await harness.device.hear(action, "in") }
            await harness.finishWriting()

            #expect(try await harness.callRow().body == body)
        }
    }

    struct Ending: CustomTestStringConvertible {
        let testDescription: String
        let outcome: CallOutcome
        let unreadCount: Int
        let run: @MainActor @Sendable (CallDevice) async throws -> Void
    }

    nonisolated static let endings = [
        Ending(testDescription: "nobody answers", outcome: .missed, unreadCount: 1) { await $0.pass(.seconds(65)) },
        Ending(testDescription: "the caller gives up", outcome: .missed, unreadCount: 1) { await $0.hear(.retract(CallEndReason(.cancel)), "in") },
        Ending(testDescription: "the phone answers", outcome: .answeredElsewhere, unreadCount: 0) { await $0.overhear(.proceed, "in") },
        Ending(testDescription: "the phone declines", outcome: .declinedElsewhere, unreadCount: 0) {
            await $0.overhear(.reject(CallEndReason(.decline)), "in")
        },
        Ending(testDescription: "the user declines", outcome: .declined, unreadCount: 0) { try $0.service.decline(#require($0.service.calls.first?.id)) },
        Ending(testDescription: "it is answered here", outcome: .answered, unreadCount: 0) {
            try await $0.connectCall("in")
            try $0.service.hangUp(#require($0.current?.id))
        }
    ]

    @Test(arguments: endings)
    func `only a missed call counts as unread`(ending: Ending) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            await harness.device.hear(.propose([.audio]), "in")

            try await ending.run(harness.device)
            await harness.finishWriting()

            #expect(try await harness.outcome() == ending.outcome)
            #expect(await harness.unreadCount == ending.unreadCount)
            #expect(harness.chat.openConversations.first?.unreadCount == ending.unreadCount)
        }
    }

    @Test
    func `a call answered on the phone during Do Not Disturb leaves an answered row and nothing unread`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            harness.device.accounts.isDoNotDisturb = true
            await harness.device.hear(.propose([.audio]), "in")
            await harness.finishWriting()
            #expect(await harness.unreadCount == 0)

            await harness.device.overhear(.proceed, "in")
            await harness.finishWriting()

            #expect(try await harness.outcome() == .answeredElsewhere)
            #expect(await harness.unreadCount == 0)
            #expect(harness.announced.isEmpty)
        }
    }

    /// Nothing in memory tells of the old call after a restart.
    @Test
    func `an answered call that uses the id of an old one of the other side leaves its message alone`() async throws {
        try await withTemporaryDirectory { folder in
            let store = MockPersistenceStore()
            let clock = ManualClock(isHeld: true)
            let before = try await CallRecordHarness(in: folder, store: store, clock: clock)
            try await before.device.call()
            try before.device.service.hangUp(#require(before.device.current?.id))
            await before.finishWriting()
            let old = try await before.callRow()
            #expect(old.call?.outcome == .cancelled)

            let after = try await CallRecordHarness(in: folder, store: store, clock: clock)
            await after.device.hear(.propose([.audio]), "own-1")
            try await after.device.connectCall("own-1")
            await after.finishWriting()

            #expect(try await after.rows() == [old])
        }
    }

    // MARK: - Reading

    @Test(arguments: [false, true])
    func `a chat read past a call has nothing unread once the call turns out missed`(isInView: Bool) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            if isInView {
                try await harness.receiveText("Hi")
                await harness.chat.selectConversation(harness.conversation?.id)
                await harness.device.pass(.seconds(10))
            }
            await harness.device.hear(.propose([.audio]), "in")
            await harness.finishWriting()
            if !isInView { try await harness.readChat() }

            await harness.device.pass(.seconds(65))
            await harness.finishWriting()

            #expect(try await harness.outcome() == .missed)
            #expect(await harness.unreadCount == 0)
        }
    }

    @Test
    func `an answered call after an unread message leaves the new messages starting at the message`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.receiveText("Old")
            try await harness.readChat()
            await harness.device.pass(.seconds(10))
            let new = try await harness.receiveText("New")
            await harness.device.pass(.seconds(10))
            await harness.device.hear(.propose([.audio]), "in")
            await harness.device.overhear(.proceed, "in")
            await harness.finishWriting()

            let start = try await harness.chat.unreadStart(in: #require(await harness.conversation?.id))

            #expect(start?.messageID == new)
            #expect(await harness.unreadCount == 1)
        }
    }

    @Test
    func `reading up to a message before an answered call leaves nothing unread`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            let text = try await harness.receiveText("Hi")
            await harness.device.pass(.seconds(10))
            await harness.device.hear(.propose([.audio]), "in")
            await harness.device.overhear(.proceed, "in")
            await harness.finishWriting()
            let message = try #require(try await harness.rows().first { $0.id == text })

            await harness.chat.moveReadPosition(to: message, in: message.conversationID, isReadHere: false)

            #expect(await harness.unreadCount == 0)
        }
    }

    @Test(arguments: [true, false])
    func `calling from the phone reads the chat up to the call, and calling from here leaves the count`(isPlacedElsewhere: Bool) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.receiveText("Call me")
            await harness.device.pass(.seconds(10))

            if isPlacedElsewhere {
                await harness.device.overhear(.propose([.audio]), "out")
            } else {
                try await harness.device.service.startCall(with: "bob@example.com", accountID: CallRecordHarness.accountID)
            }
            await harness.finishWriting()

            #expect(try await harness.callRow().isOutgoing)
            #expect(await harness.unreadCount == (isPlacedElsewhere ? 0 : 1))
        }
    }

    /// Of two calls that tie, the one with the lower id goes on.
    @Test func `the phone's call reads the chat too when it takes the place of the other side's`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.receiveText("Call me")
            await harness.device.pass(.seconds(10))
            await harness.device.hear(.propose([.audio]), "b")
            await harness.finishWriting()
            try #require(await harness.unreadCount == 1)

            await harness.device.overhear(.propose([.audio]), "a")
            await harness.finishWriting()

            #expect(try await harness.callRow().isOutgoing)
            #expect(await harness.unreadCount == 0)
        }
    }

    // MARK: - The Chat's Preview

    /// A message can come within the second of the call.
    @Test(arguments: [nil, .seconds(10), .zero] as [Duration?])
    func `the preview tells how a call went, unless a message came after it`(messageDelay: Duration?) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            await harness.device.hear(.propose([.audio]), "in")
            await harness.finishWriting()
            #expect(await harness.conversation?.lastMessagePreview == "Audio call")
            if let messageDelay {
                await harness.device.pass(messageDelay)
                try await harness.receiveText("Pick up")
            }

            await harness.device.hear(.retract(CallEndReason(.cancel)), "in")
            await harness.finishWriting()

            #expect(await harness.conversation?.lastMessagePreview == (messageDelay == nil ? "Missed audio call" : "Pick up"))
        }
    }

    // MARK: - Attention

    @Test
    func `a missed call that rang here draws attention once`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            await harness.device.hear(.propose([.audio]), "in")
            await harness.finishWriting()
            #expect(harness.announced.isEmpty)

            await harness.device.pass(.seconds(65))
            await harness.device.hear(.retract(CallEndReason(.cancel)), "in")
            await harness.finishWriting()

            #expect(harness.announced == ["Missed audio call"])
        }
    }

    @Test
    func `a call that did not ring here draws none`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            harness.device.accounts.isDoNotDisturb = true
            await harness.device.hear(.propose([.audio]), "in")

            await harness.device.pass(.seconds(65))
            await harness.finishWriting()

            #expect(try await harness.outcome() == .missed)
            #expect(await harness.unreadCount == 1)
            #expect(harness.announced.isEmpty)
        }
    }

    // MARK: - What a Call Is Not

    @Test
    func `a correction or retraction that names a call's id changes nothing`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            await harness.device.hear(.propose([.audio]), "in")
            await harness.device.hear(.retract(CallEndReason(.cancel)), "in")
            await harness.finishWriting()
            let before = try await harness.callRow()
            let sender = try #require(JID.parse(CallRecordHarness.bob))

            await harness.chat.handleEvent(
                .messageCorrected(originalID: "in", newBody: "Edited", replyFallbackRange: nil, from: sender, messageType: .chat),
                accountID: CallRecordHarness.accountID
            )
            await harness.chat.handleEvent(.messageRetracted(originalID: "in", from: sender, messageType: .chat), accountID: CallRecordHarness.accountID)
            let archived = ["<replace xmlns='urn:xmpp:message-correct:0' id='in'/><body>Edited</body>", "<retract xmlns='urn:xmpp:message-retract:1' id='in'/>"]
            let conversation = try #require(await harness.conversation)
            let page = try archived.map { try archivedMessage($0) }
            let converted = try await harness.chat.convertAndDedup(
                archived: page, conversation: conversation, read: ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: false, countsSince: nil),
                accountJID: #require(BareJID.parse(CallRecordHarness.alice)), accountID: CallRecordHarness.accountID
            )
            #expect(converted.amendments.count == 2)
            await harness.chat.applyArchivedAmendments(converted.amendments, in: conversation, accountID: CallRecordHarness.accountID)

            #expect(try await harness.callRow() == before)
        }
    }

    private func archivedMessage(_ content: String) throws -> ArchivedMessage {
        let xml = "<message type='chat' from='\(CallRecordHarness.bob)' to='\(CallRecordHarness.alice)' id='\(UUID().uuidString)'>\(content)</message>"
        let stanzas = XMPPStreamParser().parse(Array((testServerStreamOpen + xml).utf8)).compactMap { event in
            if case let .stanzaReceived(element) = event { element } else { nil }
        }
        let message = try XMPPMessage(element: #require(stanzas.first))
        return ArchivedMessage(messageID: UUID().uuidString, forwarded: ForwardedMessage(message: message, timestamp: "2027-01-15T10:00:00Z"))
    }

    /// Some apps add a body for those that know no calls.
    @Test(arguments: [false, true])
    func `a proposal with a body becomes no message`(isCarbon: Bool) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            let message = try archivedMessage(
                "<propose xmlns='urn:xmpp:jingle-message:0' id='in'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose><body>Call</body>"
            ).forwarded.message

            await harness.chat.handleEvent(
                isCarbon ? .messageCarbonReceived(ForwardedMessage(message: message, timestamp: nil)) : .messageReceived(message),
                accountID: CallRecordHarness.accountID
            )

            #expect(await harness.conversation == nil)
        }
    }

    @Test
    func `a room occupant's proposal makes no call and no chat`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            let room = try #require(BareJID.parse("room@conference.example.com"))
            harness.device.accounts.rooms = [room]
            await harness.store.addConversation(Conversation(
                id: UUID(), accountID: CallRecordHarness.accountID, jid: room, type: .groupchat, isMuted: false, unreadCount: 0, createdAt: Date()
            ))
            try await harness.chat.loadConversations(for: CallRecordHarness.accountID)
            harness.device.onReceive = { await harness.chat.handleEvent($0, accountID: CallRecordHarness.accountID) }

            await harness.device.hear(.propose([.audio]), "in", from: "\(room)/bob")
            await harness.finishWriting()

            #expect(try await harness.store.fetchConversations(for: CallRecordHarness.accountID).map(\.jid) == [room])
        }
    }

    // MARK: - Deleted Chats

    @Test
    func `the end of a call does not bring back a chat deleted during it`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            await harness.device.hear(.propose([.audio]), "in")
            await harness.finishWriting()
            let id = try #require(await harness.conversation?.id)
            try await harness.transcripts.deleteTranscripts(for: id)
            try await harness.store.deleteConversation(id)

            await harness.device.pass(.seconds(65))
            await harness.finishWriting()

            #expect(await harness.conversation == nil)
            #expect(try await harness.transcripts.fetchMessages(for: id, before: nil, limit: 10).isEmpty)
        }
    }

    // MARK: - Two Processes

    @Test(arguments: [false, true])
    func `the app and a command over the same files store and count a missed call once`(commandHearsFirst: Bool) async throws {
        try await withTemporaryDirectory { folder in
            let clock = ManualClock(isHeld: true)
            let app = try await CallRecordHarness(in: folder, clock: clock)
            let command = try await CallRecordHarness(in: folder, store: app.store, hasEngine: false, clock: clock)
            for harness in commandHearsFirst ? [command, app] : [app, command] {
                await harness.device.hear(.propose([.audio]), "in")
            }

            clock.advance(by: .seconds(65))
            await app.finishWriting()
            await command.device.settle()
            clock.advance(by: .seconds(3))
            await command.finishWriting()

            #expect(command.device.outcome("in") == .missed)
            #expect(try await app.outcome() == .missed)
            #expect(await app.unreadCount == 1)
        }
    }

    @Test
    func `a command alone stores a call after giving an app time to, and its own decline at once`() async throws {
        try await withTemporaryDirectory { folder in
            let command = try await CallRecordHarness(in: folder, hasEngine: false)
            await command.device.hear(.propose([.audio]), "in")
            #expect(await command.conversation == nil)

            try command.device.service.decline(#require(command.device.service.calls.first?.id))
            try await eventually { try await command.rows().first?.call?.outcome == .declined }
            await command.device.pass(.seconds(3))
            await command.finishWriting()
            #expect(try await command.outcome() == .declined)
        }
    }

    // MARK: - Text

    struct Reading {
        let record: CallRecord
        let detail: String?
        let summary: String
    }

    nonisolated static let readings = [
        Reading(record: CallRecord(callID: "a"), detail: nil, summary: "Audio call"),
        Reading(record: CallRecord(callID: "a", media: [.audio, .video], outcome: .missed), detail: nil, summary: "Missed video call"),
        Reading(
            record: CallRecord(callID: "a", outcome: .missedWhileOnCall), detail: "You were on a call", summary: "Missed audio call, you were on a call"
        ),
        Reading(record: CallRecord(callID: "a", outcome: .answered, length: 3723), detail: "1:02:03", summary: "Audio call, 1:02:03"),
        Reading(
            record: CallRecord(callID: "a", outcome: .answered, length: 7, problem: .connectionLost), detail: "0:07 · Connection lost",
            summary: "Audio call, 0:07, connection lost"
        ),
        Reading(record: CallRecord(callID: "a", outcome: .failed), detail: "Could not connect", summary: "Audio call, could not connect"),
        Reading(record: CallRecord(callID: "a", outcome: .failed, problem: .notEncrypted), detail: "Not encrypted", summary: "Audio call, not encrypted"),
        Reading(
            record: CallRecord(callID: "a", outcome: .failed, problem: .refused(text: "See https://example.com")), detail: "See https://example.com",
            summary: "Audio call, could not connect"
        )
    ]

    @Test(arguments: readings)
    func `a call reads in plain words, without what a server said where links are followed`(reading: Reading) {
        #expect(reading.record.detail == reading.detail)
        #expect(reading.record.summary == reading.summary)
    }
}
