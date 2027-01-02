import Testing
@testable import DuckoXMPP

/// Reading the key a device publishes leaves the module as it was: it asks only for the bundle a send would read,
/// builds no session, and has the trust guard hold nothing.
struct OMEMOPublishedFingerprintTests {
    private let own: TestOMEMOIdentity
    private let contact: TestOMEMOIdentity

    init() throws {
        self.own = try makeTestOMEMOIdentity(deviceID: 100, preKeyIDs: [1])
        self.contact = try makeTestOMEMOIdentity(deviceID: 200, preKeyIDs: [7])
    }

    @Test(arguments: OMEMOWireFormat.allCases)
    func `A device on one list has the key of that version's bundle`(version: OMEMOWireFormat) async throws {
        let answer = try bundleAnswer(in: version, signedBy: contact, preKeys: contact.preKeys)

        let fingerprint = try await publishedFingerprint(listedIn: [version], bundleNodes: [bundleNode(version)]) { _ in answer }

        #expect(try fingerprint == omemoFingerprint(of: OMEMOX3DH.identityKey(of: contact.identityKeyPair, format: version), format: version))
    }

    @Test func `A device on neither list has the key of its OMEMO 2 bundle`() async throws {
        let answer = bundleItems(for: contact)

        let fingerprint = try await publishedFingerprint(listedIn: [], bundleNodes: [bundleNode(.omemo2)]) { _ in answer }

        #expect(fingerprint == omemoFingerprint(of: contact.identityKeyPair.publicKeyBytes, format: .omemo2))
    }

    /// A send to the device uses OMEMO 2, so its legacy key would be one it receives nothing under.
    @Test func `A device on both lists without an OMEMO 2 bundle has no key, though its legacy bundle works`() async throws {
        let legacyAnswer = try bundleAnswer(in: .legacy, signedBy: contact, preKeys: contact.preKeys)

        let fingerprint = try await publishedFingerprint(listedIn: [.omemo2, .legacy], bundleNodes: [bundleNode(.omemo2)]) { node in
            guard node == bundleNode(.legacy) else { throw XMPPStanzaError(errorType: .cancel, condition: .itemNotFound) }
            return legacyAnswer
        }

        #expect(fingerprint == nil)
    }

    @Test(arguments: OMEMOWireFormat.allCases)
    func `A bundle whose signature another key made gives no key`(version: OMEMOWireFormat) async throws {
        let answer = try bundleAnswer(in: version, signedBy: own, preKeys: contact.preKeys)

        let fingerprint = try await publishedFingerprint(listedIn: [version], bundleNodes: [bundleNode(version)]) { _ in answer }

        #expect(fingerprint == nil)
    }

    @Test(arguments: OMEMOWireFormat.allCases)
    func `A bundle without pre-keys gives no key`(version: OMEMOWireFormat) async throws {
        let answer = try bundleAnswer(in: version, signedBy: contact, preKeys: [])

        let fingerprint = try await publishedFingerprint(listedIn: [version], bundleNodes: [bundleNode(version)]) { _ in answer }

        #expect(fingerprint == nil)
    }

    @Test(arguments: OMEMOWireFormat.allCases, [true, false])
    func `A device without a bundle has no key`(version: OMEMOWireFormat, isItemNotFound: Bool) async throws {
        let fingerprint = try await publishedFingerprint(listedIn: [version], bundleNodes: [bundleNode(version)]) { _ in
            if isItemNotFound { throw XMPPStanzaError(errorType: .cancel, condition: .itemNotFound) }
            return nil
        }

        #expect(fingerprint == nil)
    }

    @Test(arguments: OMEMOWireFormat.allCases)
    func `A bundle fetch that times out throws`(version: OMEMOWireFormat) async {
        let error = await #expect(throws: XMPPClientError.self) {
            try await publishedFingerprint(listedIn: [version], bundleNodes: [bundleNode(version)]) { _ in throw XMPPClientError.timeout }
        }

        guard case .timeout = error else {
            Issue.record("Expected a timeout, got \(String(describing: error))")
            return
        }
    }

    /// Nobody can build a session with the device, so it must not stand in the way of a decision about the others.
    @Test(arguments: [XMPPStanzaError.Condition.forbidden, .notAuthorized, .notAllowed])
    func `A device whose bundle may not be read has no key`(condition: XMPPStanzaError.Condition) async throws {
        let fingerprint = try await publishedFingerprint(listedIn: [.omemo2], bundleNodes: [bundleNode(.omemo2)]) { _ in
            throw XMPPStanzaError(errorType: .auth, condition: condition)
        }

        #expect(fingerprint == nil)
    }

    @Test func `A bundle fetch that fails on the server throws`() async {
        let error = await #expect(throws: XMPPStanzaError.self) {
            try await publishedFingerprint(listedIn: [.omemo2], bundleNodes: [bundleNode(.omemo2)]) { _ in
                throw XMPPStanzaError(errorType: .wait, condition: .internalServerError)
            }
        }

        #expect(error?.condition == .internalServerError)
    }

    // MARK: - Fixtures

    /// The key a module reads for the contact's device once it fetched the contact's lists, of which those in `versions`
    /// hold the device. `answer` answers each bundle read by its node. Checks that the module then read `bundleNodes`
    /// alone, sent no message, and holds no session and no key, also when the read throws.
    private func publishedFingerprint(
        listedIn versions: Set<OMEMOWireFormat>, bundleNodes: [String], sourceLocation: SourceLocation = #_sourceLocation,
        answer: @escaping @Sendable (String) throws -> XMLElement?
    ) async throws -> String? {
        let peer = StubPEPPeer { iq in
            for version in OMEMOWireFormat.allCases {
                if let list = deviceListItems(versions.contains(version) ? [200] : [], answering: iq, in: version) { return list }
            }
            return try answer(requestedNode(iq) ?? "")
        }
        let trustGuard = OMEMOTrustGuard()
        let module = makeInstalledModule(identity: own.data, peer: peer, trustGuard: trustGuard)
        #expect(try await module.fetchListedDevices(of: contactJID) == (versions.isEmpty ? [] : [200]), sourceLocation: sourceLocation)
        let listReads = peer.iqs.count
        let guardStamp = trustGuard.currentStamp()

        let result: Result<String?, any Error>
        do {
            result = try await .success(module.publishedFingerprint(of: contactJID, deviceID: 200))
        } catch {
            result = .failure(error)
        }

        let requests = peer.iqs.dropFirst(listReads)
        #expect(requests.map(requestedNode) == bundleNodes, sourceLocation: sourceLocation)
        #expect(requests.allSatisfy { $0.attribute("type") == "get" && $0.attribute("to") == contactJID.description }, sourceLocation: sourceLocation)
        #expect(peer.stanzas.isEmpty, sourceLocation: sourceLocation)
        #expect(module.allSessionEntries().isEmpty, sourceLocation: sourceLocation)
        #expect(peer.sessionEstablishedPreKeyIDs.isEmpty, sourceLocation: sourceLocation)
        #expect(trustGuard.currentStamp() == guardStamp, sourceLocation: sourceLocation)
        #expect(trustGuard.heldFingerprint(peer: contactJID, deviceID: 200).isEmpty, sourceLocation: sourceLocation)
        return try result.get()
    }

    /// The answer to a read of the contact's bundle in `version`, which lists `preKeys` and whose signed pre-key and
    /// signature are `signer`'s.
    private func bundleAnswer(in version: OMEMOWireFormat, signedBy signer: TestOMEMOIdentity, preKeys: [OMEMOPreKey]) throws -> XMLElement {
        let signature = switch version {
        case .omemo2: signer.signedPreKey.signature
        case .legacy: try OMEMOLegacySignature.sign(signedPreKey: signer.signedPreKey.publicKeyBytes, with: signer.identityKeyPair)
        }
        let bundle = try OMEMOBundle(
            deviceID: OMEMODeviceID(value: contact.data.deviceID), identityKey: OMEMOX3DH.identityKey(of: contact.identityKeyPair, format: version),
            signedPreKeyID: signer.signedPreKey.keyID, signedPreKey: signer.signedPreKey.publicKeyBytes, signedPreKeySignature: signature,
            preKeys: preKeys.map { OMEMOBundle.PreKeyPublic(id: $0.keyID, publicKey: $0.publicKeyBytes) }
        )
        return switch version {
        case .omemo2: bundleItems(bundle)
        case .legacy: legacyBundleItems(bundle)
        }
    }
}

private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!

private func bundleNode(_ version: OMEMOWireFormat) -> String {
    switch version {
    case .omemo2: XMPPNamespaces.omemoBundles
    case .legacy: XMPPNamespaces.omemoLegacyBundles(deviceID: 200)
    }
}

private func requestedNode(_ iq: XMLElement) -> String? {
    iq.child(named: "pubsub")?.child(named: "items")?.attribute("node")
}
