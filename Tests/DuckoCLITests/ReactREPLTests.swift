import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI
@testable import DuckoCore

/// `/react` adds an emoji to the newest recent message that takes a reaction, or removes it there.
@MainActor
struct ReactREPLTests {
    private static let chatID = UUID()

    /// Runs `body` in a connected JSON session of `alice@example.com` whose chat with bob holds `messages`, oldest first.
    private static func withSession(
        messages: [ChatMessage], isEncryptedForLegacyDevice: Bool = false, _ body: (REPLContext, MockTransport) async throws -> Void
    ) async throws {
        let transport = MockTransport()
        await replyWithLegacyOMEMODevice(of: "bob@example.com", on: transport)
        let pep = PEPModule()
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let environment = try await AppEnvironment(
            store: store, transcripts: transcripts, credentialStore: NullCredentialStore(),
            omemoStore: MockOMEMOStore.trustingLegacyDevice(of: "bob@example.com", for: "alice@example.com"),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ChatModule(), pep, OMEMOModule(pepModule: pep)])
        )
        let accountService = environment.accountService
        let accountID = try await accountService.createAccount(jidString: "alice@example.com", host: "example.com", port: 5222)
        try await store.addConversation(Conversation(
            id: chatID, accountID: accountID, jid: #require(BareJID.parse("bob@example.com")), type: .chat, isMuted: false, unreadCount: 0,
            encryptionEnabled: isEncryptedForLegacyDevice, createdAt: Date()
        ))
        try await transcripts.appendMessages(messages)
        let connection = Task { @MainActor in try await accountService.connect(accountID: accountID, password: "secret") }
        await signInWithoutTLS(on: transport)
        try await awaitConnected(accountID, on: accountService)
        try await body(
            REPLContext(formatter: JSONFormatter(), environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("alice@example.com"))),
            transport
        )
        await accountService.disconnect(accountID: accountID)
        _ = await connection.result
    }

    private static func message(
        _ stanzaID: String, at offset: TimeInterval, outgoing: Bool = false, errorText: String? = nil,
        retracted: Bool = false, undecryptable: Bool = false
    ) -> ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: chatID, stanzaID: stanzaID, fromJID: outgoing ? "alice@example.com" : "bob@example.com", body: "Hi",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset), isOutgoing: outgoing, isDelivered: false, isEdited: false,
            type: "chat", errorText: errorText, isRetracted: retracted, isEncrypted: undecryptable, isUndecryptable: undecryptable
        )
    }

    private static func react(_ arguments: String, context: REPLContext) async throws -> [String: String] {
        let line = await reactREPLLine(arguments, context: context)
        return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
    }

    private static func sentReactions(on transport: MockTransport) async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.contains(XMPPNamespaces.reactions) && $0.hasPrefix("<message") }
    }

    @Test func `the newest message gets the emoji, also an own one, and loses it the second time`() async throws {
        try await Self.withSession(messages: [Self.message("m1", at: 0), Self.message("m2", at: 1, outgoing: true)]) { context, transport in
            let added = try await Self.react("bob@example.com 👍", context: context)
            let removed = try await Self.react("bob@example.com 👍", context: context)

            #expect(added == [
                "type": "command_result", "action": "react", "original_id": "m2", "emoji": "👍", "added": "true", "encrypted": "false",
                "message": "Added 👍 to message: m2"
            ])
            #expect(removed["original_id"] == "m2")
            #expect(removed["added"] == "false")
            let sent = await Self.sentReactions(on: transport)
            #expect(sent.map { $0.contains("👍") } == [true, false])
        }
    }

    @Test func `messages that take no reaction are skipped`() async throws {
        try await Self.withSession(messages: [
            Self.message("m1", at: 0), Self.message("m2", at: 1, outgoing: true, errorText: "Refused"),
            Self.message("m3", at: 2, undecryptable: true), Self.message("m4", at: 3, retracted: true)
        ]) { context, _ in
            let record = try await Self.react("bob@example.com 👍", context: context)

            #expect(record["original_id"] == "m1")
        }
    }

    @Test func `a chat without a message that takes a reaction is reported and nothing is sent`() async throws {
        try await Self.withSession(messages: [Self.message("m1", at: 0, retracted: true)]) { context, transport in
            let record = try await Self.react("bob@example.com 👍", context: context)

            #expect(record == ["type": "recent_message_empty", "purpose": "react"])
            #expect(await Self.sentReactions(on: transport).isEmpty)
        }
    }

    @Test(arguments: [
        ("bob@example.com nice", "A reaction is a single emoji"), ("bob@example.com 👍🎉", "A reaction is a single emoji"),
        ("bob@example.com", "Usage: /react <jid> <emoji>"), ("bob@example.com 👍 🎉", "Usage: /react <jid> <emoji>")
    ])
    func `anything but one emoji is refused and nothing is sent`(arguments: String, message: String) async throws {
        try await Self.withSession(messages: [Self.message("m1", at: 0)]) { context, transport in
            let record = try await Self.react(arguments, context: context)

            #expect(record == ["type": "error", "message": message])
            #expect(await Self.sentReactions(on: transport).isEmpty)
        }
    }

    /// It says so in its result, where the app asks first.
    @Test func `a reaction that goes out in the clear from an encrypted chat is sent at once and reported so`() async throws {
        try await Self.withSession(messages: [Self.message("m1", at: 0)], isEncryptedForLegacyDevice: true) { context, transport in
            let record = try await Self.react("bob@example.com 👍", context: context)

            #expect(record["added"] == "true")
            #expect(record["encrypted"] == "false")
            #expect(record["message"] == "Added 👍 to message: m1 (not encrypted)")
            #expect(await Self.sentReactions(on: transport).count == 1)
        }
    }

    @Test func `a reaction refused before its send ends is reported as refused, not as removed`() async throws {
        try await Self.withSession(messages: [Self.message("m1", at: 0)]) { context, transport in
            await transport.blockSends { $0.hasPrefix("<message") }
            let line = Task { try await Self.react("bob@example.com 👍", context: context) }
            try #require(await boundedOutcome(timeout: arrivalTimeout) { await transport.waitForBlockedSend() } != nil)
            let stanza = try #require(await transport.lastBlockedStanza)
            let id = try #require(stanza.firstMatch(of: /id="([^"]+)"/) ?? stanza.firstMatch(of: /id='([^']+)'/)).1
            let error = XMPPStanzaError(errorType: .modify, condition: .notAcceptable)
            let bob = try #require(JID.parse("bob@example.com"))
            await context.environment.chatService.handleEvent(
                .messageError(messageID: String(id), from: bob, error: error), accountID: context.accountID
            )
            await transport.releaseBlockedSends()

            #expect(try await line.value == ["type": "error", "message": "The reaction was refused"])
        }
    }
}
