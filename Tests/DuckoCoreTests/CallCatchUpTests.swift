import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Calls the archive tells about, and the messages stored for them over real transcript files.
@MainActor
struct CallCatchUpTests {
    // MARK: - Catch-Up

    @Test
    func `a call over two pages is stored and counted by the time the catch-up ends`() async throws {
        let harness = try await CatchUpHarness.connect(accountCreatedAt: Date(timeIntervalSince1970: 0)) { store, transcripts, accountID in
            let bob = try #require(BareJID.parse("bob@example.com"))
            let conversation = Conversation(
                id: UUID(), accountID: accountID, jid: bob, type: .chat, isMuted: false, lastMessageDate: Date(timeIntervalSince1970: 1_772_000_000),
                unreadCount: 0, createdAt: Date(timeIntervalSince1970: 0)
            )
            await store.addConversation(conversation)
            await transcripts.addMessage(ChatMessage(
                id: UUID(), conversationID: conversation.id, stanzaID: "old", fromJID: "bob@example.com", body: "Old",
                timestamp: Date(timeIntervalSince1970: 1_772_000_000), isOutgoing: false, isDelivered: false, isEdited: false, type: "chat"
            ))
        }
        let fixture = PreferencesFixture()
        let calls = CallService(engine: ScriptedCallEngine(name: "mac"), preferences: CallPreferences(defaults: fixture.defaults))
        let accounts = try ScriptedCallAccounts(own: #require(BareJID.parse("alice@example.com")))
        calls.accounts = accounts
        let recorder = CallRecorder(calls: calls, chat: harness.chatService)
        recorder.wire()
        func entry(_ id: String, _ content: String, at time: String) -> ArchiveEntry {
            ArchiveEntry(
                archiveID: id, message: "<message type='chat' from='bob@example.com/phone' to='alice@example.com'>\(content)</message>", stamp: "2026-03-01T\(time)Z"
            )
        }
        let propose = "<propose xmlns='urn:xmpp:jingle-message:0' id='in'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose>"

        _ = try await harness.catchUp(pages: [
            [entry("1", "<body>Hi</body>", at: "10:00:00"), entry("2", propose, at: "10:01:00")],
            [entry("3", "<retract xmlns='urn:xmpp:jingle-message:0' id='in'/>", at: "10:01:20")]
        ])

        let stored = try await harness.transcripts.fetchMessages(for: #require(harness.chatService.openConversations.first?.id), before: nil, limit: 10)
        #expect(stored.map(\.body) == ["Missed audio call", "Hi", "Old"])
        #expect(stored.first?.serverID == "2")
        #expect(harness.chatService.openConversations.first?.unreadCount == 2)
        #expect(harness.chatService.openConversations.first?.lastMessagePreview == "Missed audio call")
        #expect(harness.chatService.messagesWaitingForCatchUp(in: stored[0].conversationID).isEmpty)
        await harness.disconnect()
    }

    /// What the archive tells of a call another run stored without an outcome.
    @Test(arguments: [(CallMessage.Action.retract(CallEndReason(.cancel)), CallOutcome.missed, 1), (.proceed, .answeredElsewhere, 0)])
    func `a call proposed before the read takes its ending from it`(ending: CallMessage.Action, outcome: CallOutcome, unreadCount: Int) async throws {
        try await withTemporaryDirectory { folder in
            let store = MockPersistenceStore()
            let clock = ManualClock(isHeld: true)
            let before = try await CallRecordHarness(in: folder, store: store, clock: clock)
            await before.device.hear(.propose([.audio]), "in")
            before.device.service.purgeAccount(CallRecordHarness.accountID)
            await before.finishWriting()
            let row = try await before.callRow()
            #expect(row.call?.outcome == nil)
            clock.advance(by: .seconds(600))

            let after = try await CallRecordHarness(in: folder, store: store, clock: clock)
            try await after.device.beginSession(as: "new")
            let isOwn = ending == .proceed
            await after.catchUp(with: [isOwn ? after.fromPhone(ending, age: .seconds(590)) : after.fromBob(ending, age: .seconds(590))])

            #expect(try await after.callRow().id == row.id)
            #expect(try await after.outcome() == outcome)
            #expect(await after.unreadCount == unreadCount)
        }
    }

    @Test
    func `a call that ends while the archive is read does not ring and is missed`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")
            await harness.device.hear(.retract(CallEndReason(.cancel)), "in")

            await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(20))])

            #expect(harness.device.sent.isEmpty)
            #expect(try await harness.outcome() == .missed)
            #expect(await harness.unreadCount == 1)
        }
    }

    @Test
    func `a call the phone answered while this device was away rings no more and leaves nothing unread`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            await harness.device.hear(.propose([.audio]), "in")
            await harness.device.drop()
            await harness.device.pass(.seconds(120))
            try await harness.device.beginSession(as: "new")

            await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(120)), harness.fromPhone(.proceed, age: .seconds(100))])

            #expect(try await harness.outcome() == .answeredElsewhere)
            #expect(await harness.unreadCount == 0)
            #expect(harness.announced.isEmpty)
        }
    }

    @Test
    func `a held proposal whose answer is in the archive does not ring`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")
            await harness.device.hear(.propose([.audio]), "in", delayedBy: .seconds(30))

            await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(30)), harness.fromPhone(.proceed, age: .seconds(20))])

            #expect(harness.device.sent.isEmpty)
            #expect(try await harness.outcome() == .answeredElsewhere)
            #expect(await harness.unreadCount == 0)
        }
    }

    @Test
    func `a call placed and answered on the phone is one sent message`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")

            await harness.catchUp(with: [
                harness.fromPhone(.propose([.audio]), "out", age: .seconds(500)), harness.fromBob(.proceed, "out", age: .seconds(490)),
                harness.fromPhone(.finish(CallEndReason(.success)), "out", age: .seconds(100))
            ])

            #expect(try await harness.callRow().isOutgoing)
            #expect(try await harness.outcome() == .answeredElsewhere)
        }
    }

    @Test
    func `a call placed on the phone seconds ago stays open and gets no answer in time`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")

            await harness.catchUp(with: [harness.fromPhone(.propose([.audio]), "out", age: .seconds(5))])
            #expect(try await harness.outcome() == nil)

            await harness.device.pass(.seconds(60))
            await harness.finishWriting()
            #expect(try await harness.outcome() == .noAnswer)
        }
    }

    // MARK: - Calls of This Device

    @Test(arguments: [false, true])
    func `an answered call that is read back is not changed`(isOver: Bool) async throws {
        try await withTemporaryDirectory { folder in
            let store = MockPersistenceStore()
            let clock = ManualClock(isHeld: true)
            let harness = try await CallRecordHarness(in: folder, store: store, clock: clock)
            await harness.device.hear(.propose([.audio]), "in")
            try await harness.device.connectCall("in")
            await harness.device.pass(.seconds(100))
            if isOver { try harness.device.service.hangUp(#require(harness.device.current?.id)) }
            await harness.finishWriting()
            let before = try await harness.callRow()

            let reader = isOver ? try await CallRecordHarness(in: folder, store: store, clock: clock) : harness
            try await reader.device.beginSession(as: "new")
            let proposal = reader.fromBob(.propose([.audio]), age: .seconds(100))
            await reader.catchUp(with: [
                proposal,
                reader.device.archived(.proceed, "in", from: "\(CallRecordHarness.alice)/mac", to: CallRecordHarness.bob, age: .seconds(100))
            ])

            // The call came without the id the archive gives it.
            var read = before
            read.serverID = proposal.messageID
            #expect(before.serverID == nil)
            #expect(try await reader.callRow() == read)
            #expect(before.call?.outcome == .answered)
            #expect(before.call?.length == (isOver ? 100 : nil))
        }
    }

    @Test
    func `another process that hears of an answered call's answer does not relabel it`() async throws {
        try await withTemporaryDirectory { folder in
            let clock = ManualClock(isHeld: true)
            let app = try await CallRecordHarness(in: folder, clock: clock)
            let command = try await CallRecordHarness(in: folder, store: app.store, hasEngine: false, clock: clock)
            await app.device.hear(.propose([.audio]), "in")
            await command.device.hear(.propose([.audio]), "in")
            try await app.device.connectCall("in")
            await app.finishWriting()

            await command.device.overhear(.proceed, "in")
            clock.advance(by: .seconds(3))
            await command.finishWriting()

            #expect(command.device.outcome("in") == .answeredElsewhere)
            #expect(try await app.outcome() == .answered)
        }
    }

    @Test
    func `a tied pair read back after a restart is one message`() async throws {
        try await withTemporaryDirectory { folder in
            let store = MockPersistenceStore()
            let clock = ManualClock(isHeld: true)
            let first = try await CallRecordHarness(in: folder, store: store, clock: clock)
            try await first.device.call()
            // The lower id wins, and the user's own call becomes an answer to it.
            await first.device.hear(.propose([.audio]), "in")
            await first.finishWriting()
            let row = try await first.callRow()
            #expect(row.call == CallRecord(callID: "in", lostCallIDs: ["own-1"], outcome: .answered))
            // The first run writes no more, as after a crash.
            first.device.service.onCallChanged = nil
            clock.advance(by: .seconds(100))

            let second = try await CallRecordHarness(in: folder, store: store, clock: clock)
            try await second.device.beginSession(as: "new")
            let pair = second.tiedPair
            await second.catchUp(with: pair)

            var read = row
            read.serverID = pair[1].messageID
            #expect(try await second.rows() == [read])
        }
    }

    @Test
    func `a call that turns out to be the other side's stands on its side, and counts when nobody answers it`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")
            let own = harness.fromPhone(.propose([.audio]), "own", age: .seconds(2))
            await harness.catchUp(with: [own])
            let placed = try await harness.callRow()
            #expect(placed.isOutgoing)
            #expect(placed.serverID == own.messageID)

            await harness.device.drop()
            try await harness.device.beginSession(as: "newer")
            let winner = harness.fromBob(.propose([.audio]), age: .seconds(1))
            await harness.catchUp(with: [winner])
            await harness.device.pass(.seconds(65))
            await harness.finishWriting()

            let missed = try await harness.callRow()
            #expect(missed.id == placed.id)
            #expect(!missed.isOutgoing)
            #expect(missed.serverID == winner.messageID)
            #expect(missed.call == CallRecord(callID: "in", lostCallIDs: ["own"], outcome: .missed))
            #expect(await harness.unreadCount == 1)
            #expect(try await harness.transcripts.findMessage(serverID: winner.messageID, conversationID: missed.conversationID)?.id == placed.id)
        }
    }

    @Test
    func `a call that turns out to be the other side's is read as far as another device read it`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")
            await harness.catchUp(with: [harness.fromPhone(.propose([.audio]), "own", age: .seconds(2))])
            try await harness.chat.loadConversations(for: CallRecordHarness.accountID)
            let winner = harness.fromBob(.propose([.audio]), age: .seconds(1))
            let bob = try #require(JID.parse("bob@example.com"))
            let alice = try #require(BareJID.parse(CallRecordHarness.alice))
            harness.chat.setReadElsewhere([DisplayedPosition(chat: bob, stanzaID: winner.messageID, assignedBy: alice)], accountID: CallRecordHarness.accountID)
            await harness.chat.finishQueuedOperations()
            #expect(await harness.conversation?.readPosition == nil)

            await harness.device.drop()
            try await harness.device.beginSession(as: "newer")
            await harness.catchUp(with: [winner])
            await harness.chat.finishQueuedOperations()

            let row = try await harness.callRow()
            #expect(row.serverID == winner.messageID)
            #expect(await harness.conversation?.readPosition?.messageID == row.id)
        }
    }

    @Test
    func `a tied pair that is new here is one message that knows both ids`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")

            await harness.catchUp(with: harness.tiedPair)

            #expect(try await harness.callRow().call == CallRecord(callID: "in", lostCallIDs: ["own-1"], outcome: .answeredElsewhere))
        }
    }

    // MARK: - What Counts

    @Test(arguments: [(TimeInterval(-3600), 0), (-864_000, 1)])
    func `an old missed call counts only when the account was here already`(accountAge: TimeInterval, unreadCount: Int) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder, accountCreatedAt: CallDevice.startDate + accountAge)
            try await harness.device.beginSession(as: "new")

            await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(7200)), harness.fromBob(.retract(CallEndReason(.cancel)), age: .seconds(7180))])

            #expect(try await harness.outcome() == .missed)
            #expect(await harness.unreadCount == unreadCount)
            #expect(harness.announced.isEmpty)
        }
    }

    @Test
    func `after an incomplete read a call stays open, and the next one settles and counts it once`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "second")
            await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(300))], coverage: .incomplete)
            #expect(try await harness.outcome() == nil)
            #expect(await harness.unreadCount == 0)

            for resource in ["third", "fourth"] {
                await harness.device.drop()
                try await harness.device.beginSession(as: resource)
                await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(300))])
            }

            #expect(try await harness.outcome() == .missed)
            #expect(await harness.unreadCount == 1)
        }
    }

    @Test(arguments: [false, true])
    func `an old proposal the server had kept is missed once nothing more can come`(isAfterResume: Bool) async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            if isAfterResume {
                await harness.device.drop()
                await harness.device.resume()
            }
            await harness.device.hear(.propose([.audio]), "in", delayedBy: .seconds(300))
            if isAfterResume {
                await harness.finishWriting()
                #expect(await harness.conversation == nil)
                try await harness.device.answerPing()
            }
            await harness.finishWriting()

            #expect(!harness.device.sent.contains("ringing"))
            #expect(try await harness.outcome() == .missed)
            #expect(await harness.unreadCount == 1)
        }
    }

    // MARK: - Older Pages

    @Test
    func `an older page takes the ending from the page before and counts nothing`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            let older = [harness.fromBob(.propose([.audio]), age: .seconds(7200)), harness.fromBob(.propose([.audio]), "open", age: .seconds(7100))]

            #expect(try await harness.readOlderPage([harness.fromBob(.retract(CallEndReason(.cancel)), age: .seconds(7180))]).isEmpty)
            let messages = try await harness.readOlderPage(older)

            #expect(messages.map(\.body) == ["Missed audio call", "Audio call"])
            #expect(try await harness.rows() == messages.map { harness.asStored($0) })
            #expect(await harness.unreadCount == 0)
            #expect(try await harness.readOlderPage(older).isEmpty)
        }
    }

    @Test
    func `an ending the catch-up read first is kept for the older page with the proposal`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")
            await harness.catchUp(with: [harness.fromPhone(.proceed, age: .seconds(7180))])

            let messages = try await harness.readOlderPage([harness.fromBob(.propose([.audio]), age: .seconds(7200))])

            #expect(messages.map(\.call?.outcome) == [.answeredElsewhere])
        }
    }

    @Test
    func `an older page leaves the calls to a catch-up that still has to read them`() async throws {
        try await withTemporaryDirectory { folder in
            let harness = try await CallRecordHarness(in: folder)
            try await harness.device.beginSession(as: "new")
            let page = [
                harness.fromBob(.propose([.audio]), "old", age: .seconds(7200)),
                harness.fromBob(.propose([.audio]), age: .seconds(600)), harness.fromBob(.retract(CallEndReason(.cancel)), age: .seconds(580))
            ]

            let messages = try await harness.readOlderPage(page, missedSince: harness.device.date - 3600)
            #expect(messages.map(\.call?.callID) == ["old"])
            await harness.catchUp(with: Array(page.dropFirst()))

            #expect(try await harness.rows().map(\.body) == ["Audio call", "Missed audio call"])
            #expect(await harness.unreadCount == 1)
        }
    }

    // MARK: - Two Processes

    @Test
    func `the app and a command that read the same archive store and count a missed call once`() async throws {
        try await withTemporaryDirectory { folder in
            let clock = ManualClock(isHeld: true)
            let app = try await CallRecordHarness(in: folder, clock: clock)
            let command = try await CallRecordHarness(in: folder, store: app.store, hasEngine: false, clock: clock)
            for harness in [command, app] {
                try await harness.device.beginSession(as: "new")
                await harness.catchUp(with: [harness.fromBob(.propose([.audio]), age: .seconds(300))])
            }

            clock.advance(by: .seconds(3))
            await command.finishWriting()

            #expect(try await app.outcome() == .missed)
            #expect(await app.unreadCount == 1)
        }
    }
}

private extension CallRecordHarness {
    /// The user's call from this Mac and bob's at the same moment. Bob's has the lower id, so the Mac answered that.
    var tiedPair: [ArchivedMessage] {
        let mac = "\(Self.alice)/mac"
        return [
            device.archived(.propose([.audio]), "own-1", from: mac, to: "bob@example.com", age: .seconds(100)),
            fromBob(.propose([.audio]), age: .seconds(100)),
            device.archived(.retract(CallEndReason(.expired), isTieBreak: true), "own-1", from: mac, to: "bob@example.com", age: .seconds(99)),
            device.archived(.proceed, "in", from: mac, to: Self.bob, age: .seconds(99))
        ]
    }

    /// Reads a page of the chat's older messages, and returns the messages it added. A catch-up still has to read those since
    /// `start`.
    func readOlderPage(_ archived: [ArchivedMessage], missedSince start: Date? = nil) async throws -> [ChatMessage] {
        let bob = try #require(BareJID.parse("bob@example.com"))
        return try await chat.convertAndDedup(
            archived: archived, conversation: chat.findOrCreateDirectConversation(for: bob, accountID: Self.accountID),
            read: ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: false, countsSince: start), accountJID: #require(BareJID.parse(Self.alice)),
            accountID: Self.accountID
        ).messages
    }

    /// A received message as it reads once stored.
    func asStored(_ message: ChatMessage) -> ChatMessage {
        var message = message
        message.isDelivered = !message.isOutgoing
        return message
    }
}
