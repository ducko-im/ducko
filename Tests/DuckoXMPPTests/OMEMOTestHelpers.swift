import DuckoTestSupport
import struct os.OSAllocatedUnfairLock
@testable import DuckoXMPP

/// The time the test helpers stamp on the envelopes they encrypt.
let testEnvelopeTime = "2026-01-01T00:00:00Z"

extension OMEMOModule {
    /// Encrypts a message whose envelope carries only `plaintext` as its body.
    func encryptMessage(
        plaintext: String, to recipientJID: BareJID, recipientDeviceIDs: [UInt32]? = nil, ownDeviceIDs: [UInt32]? = nil
    ) async throws -> EncryptedMessageElements {
        try await encryptMessage(
            content: [bodyElement(plaintext)], legacyBody: plaintext, time: testEnvelopeTime, to: recipientJID,
            recipientDeviceIDs: recipientDeviceIDs, ownDeviceIDs: ownDeviceIDs
        )
    }

    func encryptGroupMessage(
        plaintext: String, roomJID: BareJID, recipients: [(jid: BareJID, deviceIDs: [UInt32])], ownDeviceIDs: [UInt32]? = nil
    ) async throws -> EncryptedMessageElements {
        try await encryptGroupMessage(
            content: [bodyElement(plaintext)], legacyBody: plaintext, time: testEnvelopeTime, roomJID: roomJID, recipients: recipients, ownDeviceIDs: ownDeviceIDs
        )
    }
}

func bodyElement(_ text: String) -> XMLElement {
    var body = XMLElement(name: "body")
    body.addText(text)
    return body
}

/// The decrypted message an encrypted-message event reports, or nil for one that could not be decrypted.
func decryptedMessage(of event: XMPPEvent) -> XMPPMessage? {
    guard case let .omemoEncryptedMessageReceived(_, .decrypted(decrypted), _) = event else { return nil }
    return decrypted.message
}

/// Whether the first key `encrypted` carries is a key exchange.
func isKeyExchange(_ encrypted: XMLElement) -> Bool {
    encrypted.child(named: "header")?.child(named: "keys")?.children(named: "key").first?.attribute("kex") == "true"
}

/// A module talking through `context`, with `identity` installed as an established session installs it.
func makeInstalledOMEMOModule(
    identity: OMEMOModule.OMEMOIdentityData, context: ModuleContext, mucModule: MUCModule? = nil
) -> OMEMOModule {
    let pepModule = PEPModule()
    pepModule.setUp(context)
    let module = OMEMOModule(pepModule: pepModule, mucModule: mucModule)
    module.setUp(context)
    module.configureIdentity(identity)
    module.handleSessionEstablished(resumed: true)
    return module
}

/// The `<pubsub>` answer to `iq` when it fetches a device list in `version`, listing `devices`, and nil for any other
/// request.
func deviceListItems(_ devices: [UInt32], answering iq: XMLElement, in version: OMEMOWireFormat = .omemo2) -> XMLElement? {
    let module = OMEMOModule(pepModule: PEPModule())
    let (node, list) = switch version {
    case .omemo2: (XMPPNamespaces.omemoDevices, module.buildDeviceListElement(devices))
    case .legacy: (XMPPNamespaces.omemoLegacyDeviceList, module.buildLegacyDeviceListElement(devices))
    }
    guard iq.child(named: "pubsub")?.child(named: "items")?.attribute("node") == node else { return nil }
    var item = XMLElement(name: "item", attributes: ["id": "current"])
    item.addChild(list)
    return pubsubItems(item, node: node)
}

/// The `<pubsub>` answer to a bundle fetch, carrying `identity`'s bundle.
func bundleItems(for identity: TestOMEMOIdentity) -> XMLElement {
    bundleItems(OMEMOPreKeyManager.buildBundle(
        deviceID: OMEMODeviceID(value: identity.data.deviceID),
        identityKeyPair: identity.identityKeyPair,
        signedPreKey: identity.signedPreKey,
        preKeys: identity.preKeys
    ))
}

/// The `<pubsub>` answer to a bundle fetch, carrying `bundle`.
func bundleItems(_ bundle: OMEMOBundle) -> XMLElement {
    var item = XMLElement(name: "item", attributes: ["id": "\(bundle.deviceID.value)"])
    item.addChild(OMEMOModule(pepModule: PEPModule()).buildBundleElement(bundle))
    return pubsubItems(item, node: XMPPNamespaces.omemoBundles)
}

/// The `<pubsub>` answer to a legacy bundle fetch, carrying `bundle`.
func legacyBundleItems(_ bundle: OMEMOBundle) -> XMLElement {
    var item = XMLElement(name: "item", attributes: ["id": "current"])
    item.addChild(OMEMOModule(pepModule: PEPModule()).buildLegacyBundleElement(bundle))
    return pubsubItems(item, node: XMPPNamespaces.omemoLegacyBundles(deviceID: bundle.deviceID.value))
}

private func pubsubItems(_ item: XMLElement, node: String) -> XMLElement {
    var items = XMLElement(name: "items", attributes: ["node": node])
    items.addChild(item)
    var pubsub = XMLElement(name: "pubsub", namespace: XMPPNamespaces.pubsub)
    pubsub.addChild(items)
    return pubsub
}

/// Answers each legacy OMEMO request `mock` sends as a server holding no legacy nodes would: a read with no items, and
/// a publish with success. A new device reads the legacy list before it takes an id, and publishes for legacy OMEMO once
/// its setup completes.
func answerLegacyRequests(on mock: MockTransport) async {
    await mock.autoReply { stanza in
        guard stanza.hasPrefix("<iq "), stanza.contains(XMPPNamespaces.omemoLegacy), let id = extractIQID(from: stanza) else { return nil }
        return "<iq type=\"result\" id=\"\(id)\"/>"
    }
}

extension OMEMOTrustGuard {
    /// Takes in one stored row for `peer`'s device, read now unless `stamp` says when, as the service merges the rows
    /// it loads.
    func mergeRow(
        peer: BareJID, deviceID: UInt32, fingerprint: String, decision: StoredTrust.Decision, loadedAfter stamp: UInt64? = nil
    ) {
        merge(
            [StoredTrust(peer: peer, deviceID: deviceID, fingerprint: fingerprint, decision: decision)],
            loadedAfter: stamp ?? currentStamp()
        )
    }
}

/// The fingerprint of a newly generated identity key, which no test identity has.
func unrelatedFingerprint() -> String {
    omemoFingerprint(of: OMEMOIdentityKeyPair().publicKeyBytes, format: .omemo2)
}

extension OMEMOModule.OMEMOIdentityData {
    /// The same keys, with `preKeys` as the one-time pre-keys, as a later connection loads only the unused ones.
    func withPreKeys(_ preKeys: [PreKeyData]) -> Self {
        Self(
            deviceID: deviceID, identityKeyRaw: identityKeyRaw, signedPreKeyID: signedPreKeyID,
            signedPreKeyRaw: signedPreKeyRaw, signedPreKeySignature: signedPreKeySignature, preKeys: preKeys
        )
    }
}

extension OMEMO2Fixtures.Device {
    /// The device's keys, as Ducko stores them.
    var identityData: OMEMOModule.OMEMOIdentityData {
        OMEMOModule.OMEMOIdentityData(
            deviceID: deviceID,
            identityKeyRaw: Array(identityKey.seed),
            signedPreKeyID: signedPreKey.id,
            signedPreKeyRaw: Array(signedPreKey.privateKey),
            signedPreKeySignature: Array(signedPreKey.signature),
            preKeys: preKeys.map { .init(keyID: $0.id, keyRaw: Array($0.privateKey)) }
        )
    }

    func restoredIdentityKey() throws -> OMEMOIdentityKeyPair {
        try OMEMOIdentityKeyPair(rawRepresentation: Array(identityKey.seed))
    }

    func restoredSignedPreKey() throws -> OMEMOSignedPreKey {
        try OMEMOSignedPreKey(
            keyID: signedPreKey.id, rawRepresentation: Array(signedPreKey.privateKey), signature: Array(signedPreKey.signature)
        )
    }

    func restoredPreKeys() throws -> [OMEMOPreKey] {
        try preKeys.map { try OMEMOPreKey(keyID: $0.id, rawRepresentation: Array($0.privateKey)) }
    }
}

/// Plays the server for a module driven without a client: records the IQs and events, and answers each IQ with
/// `answer`.
final class StubPEPPeer: Sendable {
    private struct Recorded {
        var iqs: [XMLElement] = []
        var stanzas: [XMLElement] = []
        var events: [XMPPEvent] = []
    }

    private let recorded = OSAllocatedUnfairLock(initialState: Recorded())
    private let account: FullJID
    private let refusesStanzas: Bool
    private let answer: @Sendable (XMLElement) async throws -> XMLElement?

    /// `account` is the JID the module is signed in as. With `refusesStanzas`, every stanza but an IQ fails to send.
    init(
        account: FullJID = FullJID.parse("user@example.com/res")!, refusesStanzas: Bool = false,
        answer: @escaping @Sendable (XMLElement) async throws -> XMLElement? = { _ in nil }
    ) {
        self.account = account
        self.refusesStanzas = refusesStanzas
        self.answer = answer
    }

    var context: ModuleContext {
        makeStubModuleContext(
            sendStanza: { [recorded, refusesStanzas] stanza, onAccepted in
                if refusesStanzas { throw XMPPClientError.sendFailed("The connection was closed") }
                recorded.withLock { $0.stanzas.append(stanza.element) }
                onAccepted?()
            },
            sendIQ: { [recorded, answer] iq, _ in
                recorded.withLock { $0.iqs.append(iq.element) }
                return try await answer(iq.element)
            },
            emitEvent: { [recorded] event in recorded.withLock { $0.events.append(event) } },
            connectedJID: account
        )
    }

    var iqs: [XMLElement] {
        recorded.withLock { $0.iqs }
    }

    var stanzas: [XMLElement] {
        recorded.withLock { $0.stanzas }
    }

    var bundlePublishes: [XMLElement] {
        iqs.filter { $0.xmlString.contains("<publish") && $0.xmlString.contains(XMPPNamespaces.omemoBundles) }
    }

    var sessionEstablishedPreKeyIDs: [UInt32?] {
        recorded.withLock { recorded in
            recorded.events.compactMap { event in
                if case let .omemoSessionEstablished(_, _, _, _, consumedPreKeyID) = event { consumedPreKeyID } else { nil }
            }
        }
    }

    var encryptedMessageIDs: [String?] {
        recorded.withLock { recorded in
            recorded.events.compactMap { event in
                if case let .omemoEncryptedMessageReceived(message, _, _) = event { message.id } else { nil }
            }
        }
    }

    var undecryptableMessageIDs: [String] {
        recorded.withLock { recorded in
            recorded.events.compactMap { event in
                if case let .omemoEncryptedMessageReceived(message, .undecryptable, _) = event { message.id } else { nil }
            }
        }
    }
}

/// A module with `identity` installed, as an established session installs it, talking to `peer` and checking sessions
/// against `trustGuard`.
func makeInstalledModule(
    identity: OMEMOModule.OMEMOIdentityData, peer: StubPEPPeer, trustGuard: OMEMOTrustGuard = OMEMOTrustGuard()
) -> OMEMOModule {
    let module = makeInstalledOMEMOModule(identity: identity, context: peer.context)
    module.configureTrustGuard(trustGuard)
    return module
}
