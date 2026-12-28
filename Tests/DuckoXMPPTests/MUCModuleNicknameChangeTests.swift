import DuckoTestSupport
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoXMPP

// MARK: - Helpers

private let testRoomJID = BareJID(localPart: "room", domainPart: "conference.example.com")!

/// Longer than any test runs: each test that waits answers its change, disconnects, or passes a shorter wait.
private let longWait: Duration = .seconds(10)

private func errorPresence(from address: String, id: String, condition: XMPPStanzaError.Condition = .conflict) -> String {
    """
    <presence type='error' id='\(id)' from='\(address)'>\
    <error type='cancel'><\(condition.rawValue) xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>\
    </presence>
    """
}

private func renameUnavailablePresence(from nickname: String, to newNickname: String, statusCodes: [String]) -> String {
    let statuses = statusCodes.map { "<status code='\($0)'/>" }.joined()
    return """
    <presence type='unavailable' from='room@conference.example.com/\(nickname)'><x xmlns='http://jabber.org/protocol/muc#user'>\
    <item affiliation='member' role='participant' nick='\(newNickname)'/>\(statuses)</x></presence>
    """
}

/// A room module driven without a client, joined to the test room as `me` with `other` present.
private struct JoinedRoomHarness {
    let module = MUCModule()
    private let recorded = OSAllocatedUnfairLock(initialState: [XMPPEvent]())
    private let sentStanzas = OSAllocatedUnfairLock(initialState: [XMLElement]())
    private let acceptAnswer = OSAllocatedUnfairLock<(@Sendable (XMLElement) -> String?)?>(initialState: nil)

    var events: [XMPPEvent] {
        recorded.withLock { $0 }
    }

    private init() {
        let nextID = OSAllocatedUnfairLock(initialState: 0)
        module.setUp(makeStubModuleContext(
            sendStanza: { [sentStanzas, acceptAnswer, weak module] sent, onAccepted in
                onAccepted?()
                sentStanzas.withLock { $0.append(sent.element) }
                if let answer = acceptAnswer.withLock({ $0 })?(sent.element), let module {
                    try module.handlePresence(XMPPPresence(element: stanza(answer)))
                }
            },
            emitEvent: { [recorded] event in recorded.withLock { $0.append(event) } },
            generateID: {
                nextID.withLock { id in
                    id += 1
                    return "id-\(id)"
                }
            }
        ))
    }

    static func joined() async throws -> JoinedRoomHarness {
        let harness = JoinedRoomHarness()
        try await harness.module.joinRoom(testRoomJID, nickname: "me")
        try harness.receivePresence("""
        <presence from='room@conference.example.com/other'><x xmlns='http://jabber.org/protocol/muc#user'>\
        <item affiliation='member' role='participant'/></x></presence>
        """)
        try harness.receivePresence("""
        <presence from='room@conference.example.com/me'><x xmlns='http://jabber.org/protocol/muc#user'>\
        <item affiliation='member' role='participant'/><status code='110'/></x></presence>
        """)
        return harness
    }

    func receivePresence(_ xml: String) throws {
        try module.handlePresence(XMPPPresence(element: stanza(xml)))
    }

    /// Delivers the room's answer that `answer` returns for a presence the client takes, from inside the send, so it
    /// arrives before the caller starts waiting for it.
    func answerOnAccept(_ answer: @escaping @Sendable (XMLElement) -> String?) {
        acceptAnswer.withLock { $0 = answer }
    }

    /// Starts changing the user's nickname in the test room to `nickname`, returning the change and the id of its
    /// presence once the client took it.
    func startChange(to nickname: String, refusalWait: Duration = longWait) async throws -> (Task<Void, any Error>, String) {
        let change = Task { [module] in
            try await module.changeNickname(in: testRoomJID, to: nickname, refusalWait: refusalWait)
        }
        return try await (change, sentID(to: "room@conference.example.com/\(nickname)"))
    }

    /// The id of the last presence sent to `address`, once one is sent.
    func sentID(to address: String) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(2)
        while sentPresenceID(to: address) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(sentPresenceID(to: address))
    }

    func sentPresenceID(to address: String) -> String? {
        sentStanzas.withLock { sent in
            sent.last { $0.name == "presence" && $0.attribute("to") == address }?.attribute("id")
        }
    }
}

// MARK: - Tests

enum MUCModuleNicknameChangeTests {
    struct RoomAnswer {
        @Test
        func `A refusal echoing the change's id is thrown and leaves the room as it was`() async throws {
            let harness = try await JoinedRoomHarness.joined()
            let (change, id) = try await harness.startChange(to: "renamed")

            // The refusal may come from another nickname than the one asked for.
            try harness.receivePresence(errorPresence(from: "room@conference.example.com/someone", id: id))

            let outcome = try #require(try await boundedOutcome { try await change.value })
            guard case let .failure(error as XMPPStanzaError) = outcome else {
                Issue.record("Expected the room's refusal, got \(outcome)")
                return
            }
            #expect(error.condition == .conflict)
            #expect(harness.module.confirmedNickname(in: testRoomJID) == "me")
            #expect(!harness.events.contains { if case .roomJoinRefused = $0 { true } else { false } })
        }

        @Test
        func `An error with another id leaves the change waiting and still reaches a pending join's refusal`() async throws {
            let harness = try await JoinedRoomHarness.joined()
            let otherRoom = try #require(BareJID.parse("other@conference.example.com"))
            try await harness.module.joinRoom(otherRoom, nickname: "me")
            let (change, id) = try await harness.startChange(to: "renamed")

            try harness.receivePresence(errorPresence(from: "room@conference.example.com/renamed", id: "\(id)-other"))
            try harness.receivePresence(errorPresence(from: "other@conference.example.com/me", id: "\(id)-other", condition: .registrationRequired))

            #expect(try await boundedOutcome(timeout: .milliseconds(200)) { try await change.value } == nil)
            let refusedRooms = harness.events.compactMap { if case let .roomJoinRefused(room, _, _) = $0 { room } else { nil } }
            #expect(refusedRooms == [otherRoom])
            await harness.module.handleDisconnect()
        }

        /// The room marks the 303 as the user's with status 110, or sends it from the nickname it confirmed as the
        /// user's.
        @Test(arguments: [["303", "110"], ["303"]])
        func `The user's own 303 ends the wait at once`(statusCodes: [String]) async throws {
            let harness = try await JoinedRoomHarness.joined()
            let (change, _) = try await harness.startChange(to: "renamed")

            try harness.receivePresence(renameUnavailablePresence(from: "me", to: "renamed", statusCodes: statusCodes))

            let outcome = try #require(try await boundedOutcome { try await change.value })
            try outcome.get()
        }

        /// The room answers after the client took the presence and before `changeNickname` starts waiting.
        @Test(arguments: [true, false])
        func `An answer that arrives before the caller waits still decides the change`(refuses: Bool) async throws {
            let harness = try await JoinedRoomHarness.joined()
            harness.answerOnAccept { sent in
                guard sent.attribute("to") == "room@conference.example.com/renamed", let id = sent.attribute("id") else { return nil }
                return refuses
                    ? errorPresence(from: "room@conference.example.com/renamed", id: id)
                    : renameUnavailablePresence(from: "me", to: "renamed", statusCodes: ["303", "110"])
            }

            let outcome = try #require(try await boundedOutcome {
                try await harness.module.changeNickname(in: testRoomJID, to: "renamed", refusalWait: longWait)
            })

            if refuses {
                guard case let .failure(error as XMPPStanzaError) = outcome else {
                    Issue.record("Expected the room's refusal, got \(outcome)")
                    return
                }
                #expect(error.condition == .conflict)
            } else {
                try outcome.get()
            }
            #expect(harness.module.state.withLock { $0.roomRequestWaits.isEmpty })
        }

        @Test
        func `Another occupant's 303 leaves the change waiting`() async throws {
            let harness = try await JoinedRoomHarness.joined()
            let (change, _) = try await harness.startChange(to: "renamed")

            try harness.receivePresence(renameUnavailablePresence(from: "other", to: "renamed", statusCodes: ["303"]))

            #expect(try await boundedOutcome(timeout: .milliseconds(200)) { try await change.value } == nil)
            await harness.module.handleDisconnect()
        }
    }

    struct WaitEnd {
        @Test
        func `A change to the nickname the room confirmed sends nothing and returns at once`() async throws {
            let harness = try await JoinedRoomHarness.joined()
            let joinID = harness.sentPresenceID(to: "room@conference.example.com/me")

            let outcome = try #require(try await boundedOutcome {
                try await harness.module.changeNickname(in: testRoomJID, to: "me", refusalWait: longWait)
            })

            try outcome.get()
            #expect(harness.sentPresenceID(to: "room@conference.example.com/me") == joinID)
        }

        @Test
        func `A change the room does not answer returns once the wait ends`() async throws {
            let harness = try await JoinedRoomHarness.joined()
            let (change, _) = try await harness.startChange(to: "renamed", refusalWait: .milliseconds(100))

            let outcome = try #require(try await boundedOutcome { try await change.value })

            try outcome.get()
            #expect(harness.module.state.withLock { $0.roomRequestWaits.isEmpty })
        }

        @Test
        func `A disconnect during the wait ends it`() async throws {
            let harness = try await JoinedRoomHarness.joined()
            let (change, _) = try await harness.startChange(to: "renamed")

            await harness.module.handleDisconnect()

            let outcome = try #require(try await boundedOutcome { try await change.value })
            try outcome.get()
        }

        @Test
        func `A change without a wait returns once sent and leaves nothing waiting`() async throws {
            let harness = try await JoinedRoomHarness.joined()

            try await harness.module.changeNickname(in: testRoomJID, to: "renamed")

            #expect(harness.sentPresenceID(to: "room@conference.example.com/renamed") != nil)
            #expect(harness.module.state.withLock { $0.roomRequestWaits.isEmpty })
        }
    }
}
