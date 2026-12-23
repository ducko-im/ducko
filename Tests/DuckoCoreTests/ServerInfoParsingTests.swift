import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

struct ServerInfoParsingTests {
    /// A server can list a kind of address and leave its value empty.
    @Test
    @MainActor
    func `Fetched server info leaves out empty addresses`() async throws {
        let transport = MockTransport()
        // Asked for while the account signs in.
        await transport.answerDiscoInfo(of: testJIDString)
        await transport.autoReply { stanza in
            guard stanza.contains(XMPPNamespaces.discoInfo), stanza.contains("to=\"example.com\""), let id = extractIQID(from: stanza) else { return nil }
            return "<iq type='result' id='\(id)' from='example.com'><query xmlns='\(XMPPNamespaces.discoInfo)'>"
                + "<x xmlns='jabber:x:data' type='result'><field var='FORM_TYPE' type='hidden'><value>\(XMPPNamespaces.serverInfo)</value></field>"
                + "<field var='abuse-addresses'><value/></field>"
                + "<field var='admin-addresses'><value/><value>mailto:admin@example.com</value></field></x></query></iq>"
        }
        let harness = try await makeFilterHarness(modules: [ServiceDiscoveryModule()], filters: [], transport: transport)

        let info = try await harness.accountService.fetchServerInfo(accountID: harness.accountID)

        #expect(info.contactAddresses.map(\.type) == [.admin])
        #expect(info.contactAddresses.map(\.address) == ["mailto:admin@example.com"])
        await harness.accountService.disconnect(accountID: harness.accountID)
    }

    @Test
    func `ContactAddressType raw values`() {
        #expect(ContactAddressType.admin.rawValue == "admin-addresses")
        #expect(ContactAddressType.abuse.rawValue == "abuse-addresses")
        #expect(ContactAddressType.feedback.rawValue == "feedback-addresses")
        #expect(ContactAddressType.support.rawValue == "support-addresses")
        #expect(ContactAddressType.security.rawValue == "security-addresses")
        #expect(ContactAddressType.sales.rawValue == "sales-addresses")
    }

    @Test
    func `ContactAddressType display names`() {
        #expect(ContactAddressType.admin.displayName == "Admin")
        #expect(ContactAddressType.support.displayName == "Support")
    }

    @Test
    func `ServerInfo with addresses`() {
        let info = ServerInfo(contactAddresses: [
            ContactAddress(type: .admin, address: "xmpp:admin@example.com"),
            ContactAddress(type: .abuse, address: "mailto:abuse@example.com")
        ])
        #expect(info.contactAddresses.count == 2)
        #expect(info.contactAddresses[0].type == .admin)
        #expect(info.contactAddresses[1].address == "mailto:abuse@example.com")
    }

    @Test
    func `ServerInfo empty`() {
        let info = ServerInfo(contactAddresses: [])
        #expect(info.contactAddresses.isEmpty)
    }

    @Test
    func `ContactAddress identifiable`() {
        let a = ContactAddress(type: .admin, address: "a@example.com")
        let b = ContactAddress(type: .admin, address: "b@example.com")
        #expect(a.id != b.id)
    }
}
