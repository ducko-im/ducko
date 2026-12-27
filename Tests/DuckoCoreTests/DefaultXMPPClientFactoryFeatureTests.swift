import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

struct DefaultXMPPClientFactoryFeatureTests {
    @Test
    func `The production client advertises Bits of Binary`() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())

        let (client, _) = await DefaultXMPPClientFactory().makeClient(account: account, secret: .password("secret"), resuming: nil, requireTLSOverride: nil, services: ClientServices())

        #expect(await client.availableFeatures.contains(XMPPNamespaces.bitsOfBinary))
    }

    @Test
    func `The production client asks for legacy OMEMO device-list notifications`() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())

        let (client, _) = await DefaultXMPPClientFactory().makeClient(account: account, secret: .password("secret"), resuming: nil, requireTLSOverride: nil, services: ClientServices())

        #expect(await client.availableFeatures.contains(XMPPNamespaces.omemoLegacyDeviceList + "+notify"))
    }

    @Test
    func `The production client asks for notifications of what was read on other devices`() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())

        let (client, _) = await DefaultXMPPClientFactory().makeClient(account: account, secret: .password("secret"), resuming: nil, requireTLSOverride: nil, services: ClientServices())

        #expect(await client.availableFeatures.contains(XMPPNamespaces.displayedSynchronization + "+notify"))
    }

    // MARK: - Calls

    /// The features of the client `service` would sign `account` in with.
    @MainActor
    private func features(of account: Account, in service: AccountService) async -> Set<String> {
        let (client, _) = await service.buildClient(account: account, secret: .password("secret"), resuming: nil)
        return await client.availableFeatures
    }

    @Test @MainActor
    func `Only an account with call sessions advertises calls`() async throws {
        let calling = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        let other = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.org")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        let service = makeAccountService(store: MockPersistenceStore())
        let withoutCalls = await features(of: calling, in: service)
        let sessions = JingleCallSessions()
        service.callSessions = { $0 == calling.id ? sessions : nil }

        let withCalls = await features(of: calling, in: service)

        #expect(withCalls.subtracting(withoutCalls) == [
            "urn:xmpp:jingle:apps:rtp:1", "urn:xmpp:jingle:apps:rtp:audio", "urn:xmpp:jingle:apps:rtp:video", "urn:xmpp:jingle:transports:ice-udp:1",
            "urn:xmpp:jingle:apps:dtls:0", "urn:xmpp:jingle:apps:rtp:rtcp-fb:0", "urn:xmpp:jingle:apps:rtp:rtp-hdrext:0",
            "urn:ietf:rfc:5888", "urn:ietf:rfc:5576", "urn:xmpp:jingle-message:0",
            "https://ducko.im/protocol/two-videos"
        ])
        #expect(withoutCalls.contains("urn:xmpp:jingle:1"))
        #expect(await features(of: other, in: service) == withoutCalls)
    }

    @Test
    func `The production client takes calls and finds relays only with call sessions`() async throws {
        let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())

        for sessions in [nil, JingleCallSessions()] {
            let (client, _) = await DefaultXMPPClientFactory().makeClient(account: account, secret: .password("secret"), resuming: nil, requireTLSOverride: nil, services: ClientServices(callSessions: sessions))

            let callModule = await client.module(ofType: JingleCallModule.self)
            #expect((callModule != nil) == (sessions != nil))
            #expect(await client.module(ofType: JingleModule.self)?.callModule === callModule)
            #expect(await (client.module(ofType: ExternalServicesModule.self) != nil) == (sessions != nil))
        }
    }
}
