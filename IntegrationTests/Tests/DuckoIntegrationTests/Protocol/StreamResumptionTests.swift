import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.ProtocolLayer {
    struct StreamResumptionTests {
        @Test @MainActor func `A room keeps working across a dropped and resumed connection`() async throws {
            try await TestHarness.withHarness { harness in
                // Cutting the relay drops alice as a lost network does.
                let relay = ConnectionRelay()
                harness.addCleanup { await relay.stop() }
                let server = try harness.jid(for: TestCredentials.alice).domainPart
                let relayPort = try await relay.start(forwardingTo: server, port: TestCredentials.clientPort)
                try await harness.setUp(
                    accounts: ["alice": TestCredentials.alice, "bob": TestCredentials.bob],
                    endpoints: ["alice": (host: "127.0.0.1", port: Int(relayPort))]
                )
                let alice = try #require(harness.accounts["alice"])
                let bob = try #require(harness.accounts["bob"])
                let chat = harness.environment.chatService

                let roomJID = try await harness.createEphemeralRoom(using: "alice")
                let (bobMUC, _) = try await harness.joinRoom(roomJID, as: "bob", using: "bob")
                let aliceSeesBob: @MainActor () async -> Bool = {
                    chat.participants(forRoomJIDString: roomJID.description, accountID: alice.accountID).contains { $0.nickname == "bob" }
                }
                try await alice.waitForCondition(aliceSeesBob)

                let duringDrop = "during-drop-\(UUID().uuidString.prefix(8))"
                let afterResume = "after-resume-\(UUID().uuidString.prefix(8))"
                // Everything bob sees of the room from here to the echo of his last message, which follows the resume
                // and the three waits after it.
                let untilLastEcho = TestTimeout.streamResume + TestTimeout.event * 3
                async let bobEvents = bob.collectEvents(until: { $0.isRoomMessage(body: afterResume) }, timeout: untilLastEcho)
                async let disconnected = alice.waitForEvent(matching: Self.isDisconnected)
                async let resumed = alice.waitForEvent(matching: Self.isStreamResumed, timeout: TestTimeout.streamResume)

                await relay.dropConnections()
                _ = try await disconnected
                try await bobMUC.sendMessage(to: roomJID, body: duringDrop)
                _ = try await resumed

                // The message the server replayed is stored, although it arrived ahead of `.streamResumed`.
                try await alice.waitForCondition {
                    let conversations = await (try? chat.fetchAllConversations()) ?? []
                    guard let room = conversations.first(where: { $0.jid == roomJID && $0.accountID == alice.accountID }) else { return false }
                    return await chat.loadMessages(for: room.id).contains { $0.body == duringDrop }
                }
                try await alice.waitForCondition(aliceSeesBob)

                async let received = alice.waitForEvent(matching: { $0.isRoomMessage(body: afterResume) })
                try await bobMUC.sendMessage(to: roomJID, body: afterResume)
                _ = try await received

                // Alice stayed in the room throughout: bob saw her neither leave nor join.
                let aliceChanges = try await bobEvents.filter { Self.isArrivalOrDeparture($0, of: "alice", in: roomJID) }
                #expect(aliceChanges.isEmpty)
            }
        }

        /// Only the server's own acknowledgement counts here: no receipt and no echo can stand in for it.
        @Test @MainActor func `A message sent on a live connection is acknowledged`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["alice": TestCredentials.alice])
                let alice = try #require(harness.accounts["alice"])
                let chat = harness.environment.chatService
                let bobJID = try harness.jid(for: TestCredentials.bob)
                let body = "acknowledged-\(UUID().uuidString.prefix(8))"

                async let acknowledgedID = alice.waitForEvent(extracting: Self.acknowledgedMessageID)
                try await chat.sendMessage(to: bobJID, body: body, accountID: alice.accountID)

                let conversation = try #require(chat.openConversations.first { $0.jid == bobJID && $0.accountID == alice.accountID })
                let sent = try await harness.storedMessage(in: conversation.id, for: "alice") { $0.body == body && $0.deliveryState == .sent }
                #expect(try await acknowledgedID == sent.stanzaID)
                #expect(!sent.mayNotHaveBeenSent)
            }
        }

        @Test @MainActor func `A message lost with its connection stays on its way and is acknowledged after the resume`() async throws {
            try await TestHarness.withHarness { harness in
                let relay = ConnectionRelay()
                harness.addCleanup { await relay.stop() }
                let server = try harness.jid(for: TestCredentials.alice).domainPart
                let relayPort = try await relay.start(forwardingTo: server, port: TestCredentials.clientPort)
                try await harness.setUp(
                    accounts: ["alice": TestCredentials.alice], endpoints: ["alice": (host: "127.0.0.1", port: Int(relayPort))]
                )
                let alice = try #require(harness.accounts["alice"])
                let chat = harness.environment.chatService
                let bobJID = try harness.jid(for: TestCredentials.bob)
                let body = "withheld-\(UUID().uuidString.prefix(8))"

                await relay.withholdClientData()
                try await chat.sendMessage(to: bobJID, body: body, accountID: alice.accountID)
                let conversation = try #require(chat.openConversations.first { $0.jid == bobJID && $0.accountID == alice.accountID })
                let unacknowledged = try await harness.storedMessage(in: conversation.id, for: "alice") { $0.body == body }
                #expect(unacknowledged.deliveryState == nil)
                #expect(chat.liveSendState(messageID: unacknowledged.id) == .sending)

                async let disconnected = alice.waitForEvent(matching: Self.isDisconnected)
                async let resumed = alice.waitForEvent(matching: Self.isStreamResumed, timeout: TestTimeout.streamResume)
                async let acknowledgedID = alice.waitForEvent(extracting: Self.acknowledgedMessageID, timeout: TestTimeout.streamResume)
                await relay.dropConnections()
                _ = try await disconnected
                #expect(chat.liveSendState(messageID: unacknowledged.id) == .sending)

                _ = try await resumed
                #expect(try await acknowledgedID == unacknowledged.stanzaID)
                _ = try await harness.storedMessage(in: conversation.id, for: "alice") { $0.id == unacknowledged.id && $0.deliveryState == .sent }
            }
        }

        private static func acknowledgedMessageID(_ event: XMPPEvent) -> String? {
            if case let .messageAcknowledged(messageID) = event { return messageID }
            return nil
        }

        private static func isDisconnected(_ event: XMPPEvent) -> Bool {
            if case .disconnected = event { return true }
            return false
        }

        private static func isStreamResumed(_ event: XMPPEvent) -> Bool {
            if case .streamResumed = event { return true }
            return false
        }

        private static func isArrivalOrDeparture(_ event: XMPPEvent, of nickname: String, in roomJID: BareJID) -> Bool {
            if case let .roomOccupantJoined(room, occupant) = event { return room == roomJID && occupant.nickname == nickname }
            if case let .roomOccupantLeft(room, occupant, _, _) = event { return room == roomJID && occupant.nickname == nickname }
            return false
        }
    }
}
