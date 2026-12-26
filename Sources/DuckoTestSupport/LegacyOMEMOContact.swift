import DuckoCore
import DuckoXMPP

/// Answers each request for OMEMO data on behalf of a server where `contact` has one device, which reads only legacy
/// OMEMO, and nobody else has any. A reaction in an encrypted chat with them then goes out in the clear.
public func replyWithLegacyOMEMODevice(of contact: String, on transport: MockTransport) async {
    await transport.autoReply { stanza in
        guard stanza.hasPrefix("<iq"), stanza.contains("http://jabber.org/protocol/pubsub"), let id = extractIQID(from: stanza) else { return nil }
        // A reply counts only from whom the request went to.
        let sender = stanza.firstMatch(of: /to=["']([^"']+)["']/).map { " from='\($0.1)'" } ?? ""
        guard stanza.contains("<items") else { return "<iq type='result' id='\(id)'\(sender)/>" }
        guard stanza.contains(contact), stanza.contains(XMPPNamespaces.omemoLegacyDeviceList) else {
            return "<iq type='error' id='\(id)'\(sender)><error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        }
        return "<iq type='result' id='\(id)'\(sender)><pubsub xmlns='http://jabber.org/protocol/pubsub'>"
            + "<items node='\(XMPPNamespaces.omemoLegacyDeviceList)'><item id='current'><list xmlns='\(XMPPNamespaces.omemoLegacy)'>"
            + "<device id='201'/></list></item></items></pubsub></iq>"
    }
}

public extension MockOMEMOStore {
    /// A store in which `account` trusts the device that `replyWithLegacyOMEMODevice` lists for `contact`, so a test does not
    /// depend on whether trust on first use is on.
    static func trustingLegacyDevice(of contact: String, for account: String) async throws -> MockOMEMOStore {
        let store = MockOMEMOStore()
        try await store.saveTrust(OMEMOTrust(accountJID: account, peerJID: contact, deviceID: 201, fingerprint: "", trustLevel: .trusted))
        return store
    }
}
