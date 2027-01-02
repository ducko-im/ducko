import DuckoCore
import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCLI
@testable import DuckoXMPP

private let chatID = UUID()

/// Runs `body` in a connected session of `alice@example.com` that prints with `formatter`. Her chat with bob holds
/// `messages`, oldest first. `trustOnFirstUse` says whether undecided devices count as approved.
///
/// The chat is encrypted with `omemoServer`, where bob has the devices the server lists, and with
/// `isEncryptedForLegacyDevice`, where he has one device, which reads legacy OMEMO alone. That device publishes no key
/// unless `transport` answers for it, as `publishLegacyDevice` sets one up to do.
@MainActor
func withBobsChat(
    messages: [ChatMessage], isEncryptedForLegacyDevice: Bool = false, omemoServer: OMEMOServerFixture? = nil, transport: MockTransport? = nil,
    trustOnFirstUse: Bool = true, formatter: any CLIFormatter = JSONFormatter(),
    _ body: (REPLContext, MockTransport) async throws -> Void
) async throws {
    let answersForBob = omemoServer != nil || transport != nil
    let transport = omemoServer?.transport ?? transport ?? MockTransport()
    if !answersForBob {
        await replyWithLegacyOMEMODevice(of: "bob@example.com", on: transport)
    }
    let pep = PEPModule()
    let modules = omemoServer.map { $0.modules + [HTTPUploadModule()] } ?? [ChatModule(), pep, OMEMOModule(pepModule: pep)]
    let store = MockPersistenceStore()
    let transcripts = MockTranscriptStore()
    let environment = AppEnvironment(
        store: store, transcripts: transcripts, credentialStore: NullCredentialStore(),
        omemoStore: omemoServer?.store ?? MockOMEMOStore(), trustOnFirstUse: { trustOnFirstUse },
        clientFactory: MockXMPPClientFactory(transport: transport, modules: modules)
    )
    omemoServer?.shareTrustGuard(of: environment.omemoService)
    let accountService = environment.accountService
    let accountID = try await accountService.createAccount(jidString: "alice@example.com", host: "example.com", port: 5222)
    try await store.addConversation(Conversation(
        id: chatID, accountID: accountID, jid: #require(BareJID.parse("bob@example.com")), type: .chat, isMuted: false, unreadCount: 0,
        encryptionEnabled: isEncryptedForLegacyDevice || omemoServer != nil, createdAt: Date()
    ))
    try await transcripts.appendMessages(messages)
    let connection = Task { @MainActor in try await accountService.connect(accountID: accountID, password: "secret") }
    await signInWithoutTLS(on: transport)
    try await awaitConnected(accountID, on: accountService)
    try await body(
        REPLContext(formatter: formatter, environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("alice@example.com"))),
        transport
    )
    await accountService.disconnect(accountID: accountID)
    _ = await connection.result
}

/// Answers on `transport` as a server on which `contact` has the one device `deviceID`, which reads legacy OMEMO alone and
/// publishes a usable key. Returns the key's stored fingerprint.
func publishLegacyDevice(_ deviceID: UInt32, of contact: String, on transport: MockTransport) async throws -> String {
    let identity = OMEMOIdentityKeyPair()
    let signedPreKey = try OMEMOPreKeyManager.generateSignedPreKeyData(keyID: 1, identityKeyRaw: identity.rawRepresentation)
    let bundle = try OMEMOPreKeyManager.buildLegacyBundle(
        deviceID: OMEMODeviceID(value: deviceID), identityKeyPair: identity,
        signedPreKey: OMEMOSignedPreKey(keyID: 1, rawRepresentation: signedPreKey.keyRaw, signature: signedPreKey.signature),
        preKeys: [OMEMOPreKey(keyID: 1)]
    )
    let elements = OMEMOModule(pepModule: PEPModule())
    let items = [
        XMPPNamespaces.omemoLegacyDeviceList: elements.buildLegacyDeviceListElement([deviceID]).xmlString,
        XMPPNamespaces.omemoLegacyBundles(deviceID: deviceID): elements.buildLegacyBundleElement(bundle).xmlString
    ]
    await transport.autoReply { stanza in
        guard stanza.hasPrefix("<iq"), stanza.contains(XMPPNamespaces.pubsub), let id = extractIQID(from: stanza) else { return nil }
        let isContact = stanza.contains(" to=\"\(contact)\"")
        let from = isContact ? " from='\(contact)'" : ""
        guard isContact, let item = items.first(where: { stanza.contains("\"\($0.key)\"") }) else { return "<iq type='result' id='\(id)'\(from)/>" }
        return "<iq type='result' id='\(id)'\(from)><pubsub xmlns='\(XMPPNamespaces.pubsub)'><items node='\(item.key)'>"
            + "<item id='current'>\(item.value)</item></items></pubsub></iq>"
    }
    return omemoFingerprint(of: bundle.identityKey, format: .legacy)
}

/// A message in the chat `withBobsChat` opens, from bob unless `outgoing`.
func bobsChatMessage(
    _ stanzaID: String, at offset: TimeInterval, outgoing: Bool = false, errorText: String? = nil,
    retracted: Bool = false, encrypted: Bool = false, undecryptable: Bool = false
) -> ChatMessage {
    ChatMessage(
        id: UUID(), conversationID: chatID, stanzaID: stanzaID, fromJID: outgoing ? "alice@example.com" : "bob@example.com", body: "Hi",
        timestamp: Date(timeIntervalSince1970: 1_700_000_000 + offset), isOutgoing: outgoing, isDelivered: false, isEdited: false,
        type: "chat", errorText: errorText, isRetracted: retracted, isEncrypted: encrypted || undecryptable, isUndecryptable: undecryptable
    )
}
