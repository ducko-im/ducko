import DuckoTestSupport
import Testing
@testable import DuckoXMPP

// MARK: - Helpers

private let testRoomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// Longer than any test runs: each test that waits answers its topic, disconnects, or passes a shorter wait.
private let longWait: Duration = .seconds(10)

private func refusal(from address: String = "room@conference.example.com", id: String, repeating payload: String = "") -> String {
    """
    <message type='error' id='\(id)' from='\(address)'>\(payload)\
    <error type='auth'><forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>\
    <text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>Moderators only</text></error>\
    </message>
    """
}

/// The room's notice of `topic`, from the occupant `nickname` or from the room itself when nil.
private func topicMessage(_ topic: String, from nickname: String?, id: String? = nil) -> String {
    let idAttribute = id.map { " id='\($0)'" } ?? ""
    let resource = nickname.map { "/\($0)" } ?? ""
    return "<message type='groupchat'\(idAttribute) from='room@conference.example.com\(resource)'><subject>\(topic)</subject></message>"
}

private func isTopic(_ sent: String) -> Bool {
    sent.contains("<subject")
}

/// A client joined to the test room as `me`, with the room and chat modules sharing one `MUCModule`.
private struct TopicRoom {
    let mock: MockTransport
    let client: XMPPClient
    let module: MUCModule

    static func joined() async throws -> TopicRoom {
        let mock = MockTransport()
        await mock.answerDiscoInfo(of: testRoomJID.description)
        let (client, module) = try await makeChatClient(mock: mock)
        let room = TopicRoom(mock: mock, client: client, module: module)
        try await room.module.joinRoom(testRoomJID, nickname: "me")
        await room.mock.simulateReceive("""
        <presence from='room@conference.example.com/me'><x xmlns='http://jabber.org/protocol/muc#user'>\
        <item affiliation='member' role='participant'/><status code='110'/></x></presence>
        """)
        try await eventually { room.module.confirmedNickname(in: testRoomJID) == "me" }
        return room
    }

    /// Starts setting the test room's topic, returning the call and the topic's stanza once it is written.
    func startTopic(_ topic: String, refusalWait: Duration = longWait) async throws -> (Task<Void, any Error>, XMPPMessage) {
        let change = Task { [module] in
            try await module.setSubject(in: testRoomJID, subject: topic, refusalWait: refusalWait)
        }
        let sent = try await stanza(awaitSent(on: mock, matching: isTopic))
        return (change, XMPPMessage(element: sent))
    }

    /// Everything the client reported so far, up to a room message sent to mark the end.
    func reportedEvents() async throws -> [XMPPEvent] {
        let end = "End of the test"
        await mock.simulateReceive("""
        <message type='groupchat' from='room@conference.example.com/other'><body>\(end)</body></message>
        """)
        return try await collectEvents(from: client) { event in
            if case let .roomMessageReceived(message, _) = event { message.body == end } else { false }
        }
    }
}

private func messageErrorIDs(in events: [XMPPEvent]) -> [String?] {
    events.compactMap { event -> String?? in
        if case let .messageError(messageID, _, _) = event { .some(messageID) } else { nil }
    }
}

private func expectRefusal(_ outcome: Result<Void, any Error>, sourceLocation: SourceLocation = #_sourceLocation) {
    guard case let .failure(error as XMPPStanzaError) = outcome else {
        Issue.record("Expected the room's refusal, got \(outcome)", sourceLocation: sourceLocation)
        return
    }
    #expect(error.condition == .forbidden, sourceLocation: sourceLocation)
    #expect(error.text == "Moderators only", sourceLocation: sourceLocation)
}

// MARK: - Tests

enum MUCModuleTopicTests {
    struct RoomAnswer {
        /// Prosody sends the error alone, ejabberd repeats the topic in it, and XEP-0045 §8.1 also shows it coming from
        /// an occupant address.
        @Test(arguments: [
            ("room@conference.example.com", ""),
            ("room@conference.example.com", "<subject>New topic</subject>"),
            ("room@conference.example.com/me", "<subject>New topic</subject>")
        ])
        func `A refusal echoing the topic's id is thrown and reported as nothing else`(sender: String, payload: String) async throws {
            let room = try await TopicRoom.joined()
            let (change, sent) = try await room.startTopic("New topic")
            let id = try #require(sent.id)

            await room.mock.simulateReceive(refusal(from: sender, id: id, repeating: payload))

            try expectRefusal(#require(try await boundedOutcome { try await change.value }))
            let events = try await room.reportedEvents()
            #expect(messageErrorIDs(in: events).isEmpty)
            #expect(!events.contains { if case .roomSubjectChanged = $0 { true } else { false } })
            await disconnectFast(room.client)
        }

        @Test(arguments: [("room@conference.example.com", "other-id"), ("other@conference.example.com", nil)])
        func `An error with another id or from another room is a message error and leaves the topic waiting`(
            sender: String, otherID: String?
        ) async throws {
            let room = try await TopicRoom.joined()
            let (change, sent) = try await room.startTopic("New topic")
            let id = try #require(otherID ?? sent.id)

            await room.mock.simulateReceive(refusal(from: sender, id: id))

            #expect(try await messageErrorIDs(in: room.reportedEvents()) == [id])
            #expect(try await boundedOutcome(timeout: .milliseconds(200)) { try await change.value } == nil)
            await disconnectFast(room.client)
        }

        /// Prosody sends the accepted topic back without its id, ejabberd with it. XEP-0045 §8.1 also lets the room send it
        /// from its own address.
        @Test(arguments: [(true, "me"), (false, "me"), (false, nil)])
        func `The user's own topic from the room ends the wait at once`(echoesID: Bool, sender: String?) async throws {
            let room = try await TopicRoom.joined()
            let (change, sent) = try await room.startTopic("New topic")

            await room.mock.simulateReceive(topicMessage("New topic", from: sender, id: echoesID ? sent.id : nil))

            try #require(try await boundedOutcome { try await change.value }).get()
            await disconnectFast(room.client)
        }

        /// A join replays the room's topic, which can be an older one of the user's own.
        @Test(arguments: ["me", nil])
        func `An older topic leaves the topic waiting for its refusal`(sender: String?) async throws {
            let room = try await TopicRoom.joined()
            let (change, sent) = try await room.startTopic("New topic")

            await room.mock.simulateReceive(topicMessage("Old topic", from: sender))
            try await room.mock.simulateReceive(refusal(id: #require(sent.id)))

            try expectRefusal(#require(try await boundedOutcome { try await change.value }))
            let events = try await room.reportedEvents()
            #expect(events.contains { if case .roomSubjectChanged = $0 { true } else { false } })
            #expect(messageErrorIDs(in: events).isEmpty)
            await disconnectFast(room.client)
        }

        @Test
        func `Another occupant's identical topic leaves the topic waiting`() async throws {
            let room = try await TopicRoom.joined()
            let (change, _) = try await room.startTopic("New topic")

            await room.mock.simulateReceive(topicMessage("New topic", from: "other"))

            let events = try await room.reportedEvents()
            #expect(events.contains { if case .roomSubjectChanged = $0 { true } else { false } })
            #expect(try await boundedOutcome(timeout: .milliseconds(200)) { try await change.value } == nil)
            await disconnectFast(room.client)
        }

        @Test
        func `An empty topic is sent as an empty subject and confirmed by one`() async throws {
            let room = try await TopicRoom.joined()
            let (change, sent) = try await room.startTopic("")
            #expect(sent.element.child(named: "subject") != nil)
            #expect(sent.subject == nil)

            await room.mock.simulateReceive("<message type='groupchat' from='room@conference.example.com/me'><subject/></message>")

            try #require(try await boundedOutcome { try await change.value }).get()
            await disconnectFast(room.client)
        }
    }

    struct WaitEnd {
        @Test
        func `A topic the room does not answer returns once the wait ends`() async throws {
            let room = try await TopicRoom.joined()
            let (change, _) = try await room.startTopic("New topic", refusalWait: .milliseconds(100))

            try #require(try await boundedOutcome { try await change.value }).get()

            #expect(room.module.state.withLock { $0.roomRequestWaits.isEmpty })
            await disconnectFast(room.client)
        }

        @Test
        func `The wait does not run while the topic is still being written`() async throws {
            let room = try await TopicRoom.joined()
            await room.mock.blockSends(where: isTopic)
            let change = Task { [module = room.module] in
                try await module.setSubject(in: testRoomJID, subject: "New topic", refusalWait: .milliseconds(20))
            }
            await room.mock.waitForBlockedSend()
            let id = try #require(room.module.state.withLock { $0.roomRequestWaits.keys.first?.id })
            try await Task.sleep(for: .milliseconds(200))

            await room.mock.simulateReceive(refusal(id: id))
            #expect(try await messageErrorIDs(in: room.reportedEvents()).isEmpty)
            await room.mock.releaseBlockedSends()

            try expectRefusal(#require(try await boundedOutcome { try await change.value }))
            await disconnectFast(room.client)
        }

        @Test
        func `A disconnect during the wait ends it`() async throws {
            let room = try await TopicRoom.joined()
            let (change, _) = try await room.startTopic("New topic")

            await disconnectFast(room.client)

            try #require(try await boundedOutcome { try await change.value }).get()
        }
    }

    struct WithNicknameChange {
        @Test
        func `A confirmed nickname change leaves the topic waiting`() async throws {
            let room = try await TopicRoom.joined()
            let (topic, _) = try await room.startTopic("New topic")
            let rename = Task { [module = room.module] in
                try await module.changeNickname(in: testRoomJID, to: "renamed", refusalWait: longWait)
            }
            try await awaitSent(on: room.mock) { $0.contains("room@conference.example.com/renamed") }

            await room.mock.simulateReceive("""
            <presence type='unavailable' from='room@conference.example.com/me'><x xmlns='http://jabber.org/protocol/muc#user'>\
            <item affiliation='member' role='participant' nick='renamed'/><status code='303'/><status code='110'/></x></presence>
            """)

            try #require(try await boundedOutcome { try await rename.value }).get()
            #expect(try await boundedOutcome(timeout: .milliseconds(200)) { try await topic.value } == nil)
            await disconnectFast(room.client)
        }

        @Test
        func `A confirmed topic leaves the nickname change waiting`() async throws {
            let room = try await TopicRoom.joined()
            let (topic, _) = try await room.startTopic("New topic")
            let rename = Task { [module = room.module] in
                try await module.changeNickname(in: testRoomJID, to: "renamed", refusalWait: longWait)
            }
            try await awaitSent(on: room.mock) { $0.contains("room@conference.example.com/renamed") }

            await room.mock.simulateReceive(topicMessage("New topic", from: "me"))

            try #require(try await boundedOutcome { try await topic.value }).get()
            #expect(try await boundedOutcome(timeout: .milliseconds(200)) { try await rename.value } == nil)
            await disconnectFast(room.client)
        }
    }
}
