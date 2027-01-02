import DuckoCore
import DuckoXMPP
import struct os.OSAllocatedUnfairLock
import Testing

/// A server that holds the OMEMO 2 device lists and bundles of a contact, the account and a room's members, each device
/// with a key of its own, and the account's device 100 as the one under test. It answers on `transport`, and a
/// client built from `modules`, over `store`, is that device.
public final class OMEMOServerFixture: Sendable {
    /// How the server answers a request for a device's bundle.
    public enum BundleAnswer: Sendable {
        case published
        /// The bundle lists no pre-key, so no session can be built from it.
        case withoutPreKeys
        /// The device publishes no bundle.
        case missing
        /// The request fails.
        case unreadable
    }

    private struct DeviceAddress: Hashable {
        let owner: String
        let deviceID: UInt32
    }

    private struct Device {
        let keys: OMEMOModule.OMEMOIdentityData
        var answer = BundleAnswer.published
    }

    private struct State {
        /// Nil for an address whose list cannot be read.
        var lists: [String: [UInt32]?] = [:]
        var devices: [DeviceAddress: Device] = [:]
    }

    public let account: String
    private static let thisDeviceID: UInt32 = 100
    public let room: String?
    public let transport = MockTransport()
    public let store = MockOMEMOStore()
    public let modules: [any XMPPModule]
    private let module: OMEMOModule
    private let members: [String]
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// `devices` names each address's listed devices. The account's are its other ones, which are listed beside
    /// device 100. `room` is a room without anonymity that `members` belong to.
    public init(
        account: String = "alice@example.com", devices: [String: [UInt32]], room: String? = nil, members: [String] = []
    ) async throws {
        self.account = account
        self.room = room
        self.members = members
        let pep = PEPModule()
        let muc = MUCModule()
        self.module = OMEMOModule(pepModule: pep, mucModule: muc)
        self.modules = [ChatModule(mucModule: muc), muc, pep, module]
        try setDevices([Self.thisDeviceID] + (devices[account] ?? []), of: account)
        for (owner, deviceIDs) in devices where owner != account {
            try setDevices(deviceIDs, of: owner)
        }
        let identity = try keys(of: Self.thisDeviceID, ownedBy: account)
        module.configureIdentity(identity)
        await store.seedFromIdentityData(identity, accountJID: account)
        await transport.autoReply { [self] stanza in reply(to: stanza) }
    }

    // MARK: - Devices

    /// Lists `deviceIDs`, all of them, as `owner`'s devices, or makes reading the list fail when nil. A device keeps its
    /// key and answer.
    public func setDevices(_ deviceIDs: [UInt32]?, of owner: String) throws {
        let new = try (deviceIDs ?? []).map { try (DeviceAddress(owner: owner, deviceID: $0), Device(keys: Self.newKeys(of: $0))) }
        state.withLock { state in
            state.lists[owner] = .some(deviceIDs)
            state.devices.merge(new) { known, _ in known }
        }
    }

    public func setBundle(_ answer: BundleAnswer, of deviceID: UInt32, ownedBy owner: String) {
        state.withLock { $0.devices[DeviceAddress(owner: owner, deviceID: deviceID)]?.answer = answer }
    }

    /// Publishes a bundle with another key for the device from now on. The key of device 100 in `store` and `modules` stays
    /// as it was.
    public func replaceKey(of deviceID: UInt32, ownedBy owner: String) throws {
        let device = try Device(keys: Self.newKeys(of: deviceID))
        state.withLock { $0.devices[DeviceAddress(owner: owner, deviceID: deviceID)] = device }
    }

    /// The stored fingerprint of the key the device publishes.
    public func fingerprint(of deviceID: UInt32, ownedBy owner: String) throws -> String {
        try omemoFingerprint(of: Self.bundle(of: keys(of: deviceID, ownedBy: owner)).identityKey, format: .omemo2)
    }

    /// The private keys behind the bundle the device publishes.
    private func keys(of deviceID: UInt32, ownedBy owner: String) throws -> OMEMOModule.OMEMOIdentityData {
        guard let device = state.withLock({ $0.devices[DeviceAddress(owner: owner, deviceID: deviceID)] }) else {
            throw OMEMOModuleError.bundleNotFound
        }
        return device.keys
    }

    // MARK: - Client

    /// Makes `modules` check sessions against `service`'s trust guard, as a module the service builds does.
    @MainActor
    public func shareTrustGuard(of service: OMEMOService) {
        module.configureTrustGuard(service.trustGuard(forAccountJID: account))
    }

    /// Joins `room` on the connected account as `me`, and waits until it counts as joined and has its chat.
    @MainActor
    public func joinRoom(in environment: AppEnvironment) async throws {
        guard let room, let jid = BareJID.parse(room), let accountID = environment.accountService.accounts.first(where: { $0.jid.description == account })?.id else { return }
        environment.chatService.featureSource = FixedFeatureSource(roomFeatures: [XMPPNamespaces.mucNonAnonymous])
        // A join waits for the answer.
        await transport.refuseDiscoInfo(of: room)
        try await environment.chatService.joinRoom(jid: jid, nickname: "me", accountID: accountID)
        await transport.simulateReceive(
            "<presence from='\(room)/me'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant'/><status code='110'/></x></presence>"
        )
        try await eventually {
            environment.chatService.roomMembership(forRoomJIDString: room, accountID: accountID) == .joined
                && environment.chatService.openConversations.contains { $0.jid == jid }
        }
    }

    // MARK: - Sent Messages

    /// The messages the account sent, as they went out.
    public func sentMessages() async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasPrefix("<message") }
    }

    /// For each message the account sent, the devices it was encrypted to, as `recipients(ofMessage:)` returns them.
    public func sentRecipients() async -> [[String: [UInt32]]?] {
        await sentMessages().map(Self.recipients(ofMessage:))
    }

    /// The IDs of the devices `stanza` holds a key for, sorted, by their owner's address. Nil for a message in the clear.
    public static func recipients(ofMessage stanza: String) -> [String: [UInt32]]? {
        guard stanza.contains("<encrypted") else { return nil }
        return stanza.split(separator: "<keys ").dropFirst().reduce(into: [:]) { recipients, list in
            let owner = quotedValue(after: "jid=\"", in: String(list)) ?? ""
            recipients[owner] = list.matches(of: /<key [^>]*rid="(\d+)"/).compactMap { UInt32($0.1) }.sorted()
        }
    }

    // MARK: - Server

    /// The answer to a PubSub request or to one for the room's members, and nil for anything else.
    public func reply(to stanza: String) -> String? {
        if let room, let list = affiliationListReply(to: stanza, from: room, lists: ["member": members]) { return list }
        guard stanza.hasPrefix("<iq"), stanza.contains(XMPPNamespaces.pubsub), let id = extractIQID(from: stanza) else { return nil }
        let to = quotedValue(after: " to=\"", in: stanza)
        let owner = to ?? account
        let from = to.map { " from=\"\($0)\"" } ?? ""
        let answer: Answer = if !stanza.contains("<items") {
            .empty
        } else if stanza.contains(XMPPNamespaces.omemoBundles), let deviceID = requestedItem(in: stanza).flatMap({ UInt32($0) }) {
            bundleAnswer(of: deviceID, ownedBy: owner)
        } else if stanza.contains(XMPPNamespaces.omemoDevices) {
            listAnswer(of: owner)
        } else {
            .empty
        }
        switch answer {
        case let .item(node, itemID, payload):
            return "<iq type=\"result\" id=\"\(id)\"\(from)><pubsub xmlns=\"\(XMPPNamespaces.pubsub)\"><items node=\"\(node)\">"
                + "<item id=\"\(itemID)\">\(payload)</item></items></pubsub></iq>"
        case .empty:
            return "<iq type=\"result\" id=\"\(id)\"\(from)/>"
        case .failure:
            return "<iq type=\"error\" id=\"\(id)\"\(from)><error type=\"wait\">"
                + "<internal-server-error xmlns=\"urn:ietf:params:xml:ns:xmpp-stanzas\"/></error></iq>"
        }
    }

    /// A stanza that was parsed before names the item's namespace first.
    private func requestedItem(in stanza: String) -> String? {
        stanza.range(of: "<item ").flatMap { quotedValue(after: " id=\"", in: String(stanza[$0.lowerBound...])) }
    }

    private enum Answer {
        case item(node: String, itemID: String, payload: String)
        case empty
        case failure
    }

    private func listAnswer(of owner: String) -> Answer {
        guard let list = state.withLock({ $0.lists[owner] }) else { return .empty }
        guard let list else { return .failure }
        let devices = list.map { "<device id=\"\($0)\"/>" }.joined()
        return .item(node: XMPPNamespaces.omemoDevices, itemID: "current", payload: "<devices xmlns=\"\(XMPPNamespaces.omemo)\">\(devices)</devices>")
    }

    private func bundleAnswer(of deviceID: UInt32, ownedBy owner: String) -> Answer {
        guard let device = state.withLock({ $0.devices[DeviceAddress(owner: owner, deviceID: deviceID)] }) else { return .empty }
        let listsPreKeys: Bool
        switch device.answer {
        case .published: listsPreKeys = true
        case .withoutPreKeys: listsPreKeys = false
        case .missing: return .empty
        case .unreadable: return .failure
        }
        guard let bundle = try? Self.bundle(of: device.keys, listsPreKeys: listsPreKeys) else { return .failure }
        let payload = OMEMOModule(pepModule: PEPModule()).buildBundleElement(bundle).xmlString
        return .item(node: XMPPNamespaces.omemoBundles, itemID: "\(deviceID)", payload: payload)
    }

    // MARK: - Keys

    /// New private keys for the device `deviceID`.
    public static func newKeys(of deviceID: UInt32) throws -> OMEMOModule.OMEMOIdentityData {
        let identityKey = (0 ..< 32).map { _ in UInt8.random(in: .min ... .max) }
        let signedPreKey = try OMEMOPreKeyManager.generateSignedPreKeyData(keyID: 1, identityKeyRaw: identityKey)
        return OMEMOModule.OMEMOIdentityData(
            deviceID: deviceID, identityKeyRaw: identityKey, signedPreKeyID: 1, signedPreKeyRaw: signedPreKey.keyRaw,
            signedPreKeySignature: signedPreKey.signature, preKeys: [.init(keyID: 1, keyRaw: OMEMOPreKey(keyID: 1).rawRepresentation)]
        )
    }

    private static func bundle(of keys: OMEMOModule.OMEMOIdentityData, listsPreKeys: Bool = true) throws -> OMEMOBundle {
        try OMEMOPreKeyManager.buildBundle(
            deviceID: OMEMODeviceID(value: keys.deviceID),
            identityKeyPair: OMEMOIdentityKeyPair(rawRepresentation: keys.identityKeyRaw),
            signedPreKey: OMEMOSignedPreKey(keyID: keys.signedPreKeyID, rawRepresentation: keys.signedPreKeyRaw, signature: keys.signedPreKeySignature),
            preKeys: listsPreKeys ? keys.preKeys.map { try OMEMOPreKey(keyID: $0.keyID, rawRepresentation: $0.keyRaw) } : []
        )
    }
}
