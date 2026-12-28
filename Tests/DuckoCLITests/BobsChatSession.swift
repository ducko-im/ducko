import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

private let chatID = UUID()

/// Runs `body` in a connected JSON session of `alice@example.com` whose chat with bob holds `messages`, oldest first.
@MainActor
func withBobsChat(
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

/// A message in the chat `withBobsChat` opens, from bob unless `outgoing`.
func bobsChatMessage(
    _ stanzaID: String, at offset: TimeInterval, outgoing: Bool = false, errorText: String? = nil,
    retracted: Bool = false, undecryptable: Bool = false
) -> ChatMessage {
    ChatMessage(
        id: UUID(), conversationID: chatID, stanzaID: stanzaID, fromJID: outgoing ? "alice@example.com" : "bob@example.com", body: "Hi",
        timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset), isOutgoing: outgoing, isDelivered: false, isEdited: false,
        type: "chat", errorText: errorText, isRetracted: retracted, isEncrypted: undecryptable, isUndecryptable: undecryptable
    )
}
