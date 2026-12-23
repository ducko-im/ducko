import DuckoCore
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.ProtocolLayer {
    /// Counting what arrived while an account was offline, and sharing how far its chats were read (XEP-0490).
    struct ReadStateTests {
        /// The fixture's servers also deliver what they kept for an offline user live at sign-in, so a missed message can
        /// come that way or from the archive. The archive can hold earlier messages from bob, which are history to the
        /// account and never count.
        @Test(.timeLimit(.minutes(2))) @MainActor func `Missed messages count, and read state goes both ways between two devices`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: [
                    "alice": TestCredentials.alice,
                    "bob": TestCredentials.bob
                ])
                let alice = try #require(harness.accounts["alice"])
                let aliceJID = try harness.jid(for: TestCredentials.alice)
                let bobJID = try harness.jid(for: TestCredentials.bob)
                let accountService = harness.environment.accountService
                let chatService = harness.environment.chatService
                await accountService.disconnect(accountID: alice.accountID)
                try await harness.waitUntilDisconnected("alice")
                // The account's own second counts as history.
                try await Task.sleep(for: .seconds(1))

                let bobChat = try await harness.module(ChatModule.self, for: "bob")
                var bodies = ["first", "second"].map { "\($0)-\(UUID().uuidString.prefix(8))" }
                for body in bodies {
                    try await bobChat.sendMessage(to: .bare(aliceJID), body: body)
                    // Timestamps are compared to the second.
                    try await Task.sleep(for: .seconds(1.1))
                }
                try await accountService.connect(accountID: alice.accountID, password: TestCredentials.alice.password)
                try await alice.waitForSessionReady()

                try await Self.waitForUnread(2, from: bobJID, for: alice, in: harness)
                let chat = try #require(chatService.openConversations.first { $0.jid == bobJID && $0.isDirectChat })
                // The live copies count as they come. Openfire puts no archive id on them, so they get theirs from the archive.
                _ = await chatService.finishCatchUp(of: chat)
                let missed = await chatService.loadMessages(for: chat.id).filter { bodies.contains($0.body) }
                try #require(missed.map(\.body) == bodies)

                let pepModule = PEPModule()
                let phone = try await Self.buildSecondDevice(pepModule: pepModule, harness: harness)
                // Openfire refuses a second publish to the node, so there the phone reads both at once.
                let read = TestCredentials.isPEPRepublishPreconditionBroken ? [missed[1]] : missed
                for message in read {
                    let position = try DisplayedPosition(chat: .bare(bobJID), stanzaID: #require(message.serverID), assignedBy: aliceJID)
                    try await pepModule.publishItem(
                        node: XMPPNamespaces.displayedSynchronization, itemID: bobJID.description, payload: position.toXMLElement(),
                        options: DisplayedPosition.publishOptions
                    )
                    try await Self.waitForUnread(message.id == missed[1].id ? 0 : 1, from: bobJID, for: alice, in: harness)
                }
                guard !TestCredentials.isPEPRepublishPreconditionBroken else { return }

                bodies.append("third-\(UUID().uuidString.prefix(8))")
                try await bobChat.sendMessage(to: .bare(aliceJID), body: bodies[2])
                let third = try await harness.storedMessage(in: chat.id, for: "alice") { $0.body == bodies[2] }
                let thirdID = try #require(third.serverID)
                await chatService.selectConversation(chat.id, accountID: alice.accountID)

                try await TestHarness.waitForRawEvent(in: phone.events) { event in
                    guard case let .pepItemsPublished(from, node, items) = event, from == aliceJID, node == XMPPNamespaces.displayedSynchronization else { return false }
                    return items.contains { DisplayedPosition.parse(itemID: $0.id, payload: $0.payload)?.stanzaID == thirdID }
                }
            }
        }

        // MARK: - Helpers

        /// Another of alice's devices, which gets the node's notifications once its capabilities are out.
        @MainActor
        private static func buildSecondDevice(pepModule: PEPModule, harness: TestHarness) async throws -> XMPPClient {
            pepModule.registerNotifyInterest(XMPPNamespaces.displayedSynchronization)
            let capsModule = CapsModule()
            return try await harness.buildStandaloneClient(
                for: TestCredentials.alice, resource: "phone",
                modules: [ServiceDiscoveryModule(), capsModule, PresenceModule(capsModule: capsModule), pepModule]
            )
        }

        @MainActor
        private static func waitForUnread(_ count: Int, from jid: BareJID, for account: ConnectedAccount, in harness: TestHarness) async throws {
            try await account.waitForCondition({ @MainActor in
                harness.environment.chatService.unreadCount(jidString: jid.description, accountID: account.accountID) == count
            }, timeout: TestTimeout.connect)
        }
    }
}
