import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let bobJID = BareJID(localPart: "bob", domainPart: "example.com")!
private let bobLaptop = FullJID.parse("bob@example.com/laptop")!

@MainActor
struct RosterServiceBlockingTests {
    @Test(arguments: [
        ([JID.bare(bobJID), .full(bobLaptop)], true),
        ([.full(bobLaptop)], false)
    ])
    func `A contact reads as blocked only through the entry naming its bare JID`(blockList: [JID], isBlocked: Bool) async throws {
        let fixture = RosterServiceFixture(store: MockPersistenceStore())
        let accountID = UUID()
        await fixture.deliver(.snapshot([RosterItem(jid: bobJID, subscription: .both)]), accountID: accountID)

        await fixture.service.handleEvent(.blockListLoaded(blockList), accountID: accountID)

        let contact = try #require(fixture.service.contact(jidString: bobJID.description, accountID: accountID))
        #expect(contact.isBlocked == isBlocked)
        #expect(fixture.service.blockList(for: accountID).map(\.jidString) == blockList.map(\.description).sorted())
    }

    @Test
    func `A block pushed for one device of a contact leaves the contact unblocked`() async {
        let fixture = RosterServiceFixture(store: MockPersistenceStore())
        let accountID = UUID()
        await fixture.deliver(.snapshot([RosterItem(jid: bobJID, subscription: .both)]), accountID: accountID)

        await fixture.service.handleEvent(.contactBlocked(.full(bobLaptop)), accountID: accountID)

        #expect(fixture.service.contact(jidString: bobJID.description, accountID: accountID)?.isBlocked == false)
        #expect(fixture.service.blockList(for: accountID).map(\.jidString) == [bobLaptop.description])

        // Armed: a push for the contact itself blocks it.
        await fixture.service.handleEvent(.contactBlocked(.bare(bobJID)), accountID: accountID)
        #expect(fixture.service.contact(jidString: bobJID.description, accountID: accountID)?.isBlocked == true)
    }

    @Test
    func `An address blocked before it joins the roster reads as blocked straight away, also once offline`() async {
        let store = MockPersistenceStore()
        let fixture = RosterServiceFixture(store: store)
        let accountID = UUID()
        await fixture.deliver(.snapshot([]), accountID: accountID)
        await fixture.service.handleEvent(.contactBlocked(.bare(bobJID)), accountID: accountID)

        await fixture.deliver(.delta(RosterItem(jid: bobJID, subscription: .none)), accountID: accountID)

        #expect(await store.rosterMutations.last?.blockedBareJIDs == [bobJID])
        #expect(fixture.service.contact(jidString: bobJID.description, accountID: accountID)?.isBlocked == true)
        #expect(await store.contacts.first { $0.jid == bobJID }?.isBlocked == true)
        fixture.service.purgeAccount(accountID)
        #expect(fixture.service.blockList(for: accountID).isEmpty)
        #expect(await store.contacts.first { $0.jid == bobJID }?.isBlocked == true)
    }

    @Test(arguments: [(JID.bare(bobJID), false, true), (.bare(bobJID), true, true), (.full(bobLaptop), false, false), (.full(bobLaptop), true, false)])
    func `Only a whole-contact block marks an address that joins the roster, by delta or by snapshot`(
        entry: JID, viaSnapshot: Bool, expectedBlocked: Bool
    ) async {
        let store = MockPersistenceStore()
        let fixture = RosterServiceFixture(store: store)
        let accountID = UUID()
        await fixture.deliver(.snapshot([]), accountID: accountID)
        await fixture.service.handleEvent(.contactBlocked(entry), accountID: accountID)

        let bob = RosterItem(jid: bobJID, subscription: .none)
        await fixture.deliver(viaSnapshot ? .snapshot([bob]) : .delta(bob), accountID: accountID)

        #expect(fixture.service.contact(jidString: bobJID.description, accountID: accountID)?.isBlocked == expectedBlocked)
        #expect(await store.contacts.first { $0.jid == bobJID }?.isBlocked == expectedBlocked)
    }

    @Test
    func `A block push for one contact leaves another stored as blocked when the roster changes`() async throws {
        let store = MockPersistenceStore()
        let fixture = RosterServiceFixture(store: store)
        let accountID = UUID()
        let aliceJID = try #require(BareJID.parse("alice@example.com"))
        try await fixture.prepare(accountID: accountID)
        try await store.upsertContact(Contact(id: UUID(), accountID: accountID, jid: bobJID, subscription: .both, groups: [], isBlocked: true, createdAt: Date()))
        await fixture.deliver(.cachedBaseline, accountID: accountID)

        await fixture.service.handleEvent(.contactBlocked(.bare(aliceJID)), accountID: accountID)
        await fixture.deliver(.delta(RosterItem(jid: bobJID, name: "Bob", subscription: .both)), accountID: accountID)

        #expect(fixture.service.contact(jidString: bobJID.description, accountID: accountID)?.isBlocked == true)
    }

    @Test(arguments: [false, true])
    func `A roster merge blocks only a new contact the block list names`(storedAsBlocked: Bool) {
        let item = RosterMutation.Item(RosterItem(jid: bobJID, subscription: .both))
        let accountID = UUID()

        #expect(item.merging(into: nil, accountID: accountID, blockedBareJIDs: [bobJID]).isBlocked)
        #expect(!item.merging(into: nil, accountID: accountID, blockedBareJIDs: []).isBlocked)
        let existing = Contact(id: UUID(), accountID: accountID, jid: bobJID, subscription: .both, groups: [], isBlocked: storedAsBlocked, createdAt: Date())
        #expect(item.merging(into: existing, accountID: accountID, blockedBareJIDs: [bobJID]).isBlocked == storedAsBlocked)
        #expect(item.merging(into: existing, accountID: accountID, blockedBareJIDs: []).isBlocked == storedAsBlocked)
    }

    @Test
    func `Purging an account drops its block list`() async {
        let fixture = RosterServiceFixture(store: MockPersistenceStore())
        let accountID = UUID()
        await fixture.service.handleEvent(.blockListLoaded([.bare(bobJID)]), accountID: accountID)
        #expect(!fixture.service.blockList(for: accountID).isEmpty)

        fixture.service.purgeAccount(accountID)

        #expect(fixture.service.blockList(for: accountID).isEmpty)
    }

    @Test
    func `A contact's Unblock removes its bare entry and keeps the entry for one of its devices`() async throws {
        let store = MockPersistenceStore()
        let transport = MockTransport()
        let accountService = makeAccountService(store: store, clientFactory: MockXMPPClientFactory(transport: transport, modules: [BlockingModule()]))
        let service = RosterService(store: store)
        service.setAccountService(accountService)
        let connectTask = Task { @MainActor in
            try await accountService.createAndConnect(jidString: testJIDString, password: "secret", host: "example.com", port: 5222)
        }
        await simulateNoTLSConnect(transport)
        let disco = try await sentStanza(on: transport, containing: XMPPNamespaces.discoInfo)
        try await transport.simulateReceive("""
        <iq type='result' id='\(#require(extractIQID(from: disco)))' from='example.com'>\
        <query xmlns='http://jabber.org/protocol/disco#info'><feature var='urn:xmpp:blocking'/></query></iq>
        """)
        let listRequest = try await sentStanza(on: transport, containing: "<blocklist")
        try await transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: listRequest)))'><blocklist xmlns='urn:xmpp:blocking'/></iq>")
        let accountID = try await connectTask.value
        let fixture = RosterServiceFixture(store: store, service: service)
        await fixture.deliver(.snapshot([RosterItem(jid: bobJID, subscription: .both)]), accountID: accountID)
        await service.handleEvent(.blockListLoaded([.bare(bobJID), .full(bobLaptop)]), accountID: accountID)
        let contact = try #require(service.contact(jidString: bobJID.description, accountID: accountID))
        #expect(contact.isBlocked)

        let unblock = Task { @MainActor in
            try await service.unblockContact(jidString: contact.jid.description, accountID: accountID)
        }
        let request = try await sentStanza(on: transport, containing: "<unblock")
        #expect(request.contains("jid=\"bob@example.com\""))
        #expect(!request.contains(bobLaptop.description))
        try await transport.simulateReceive("<iq type='result' id='\(#require(extractIQID(from: request)))'/>")
        try await unblock.value
        await service.handleEvent(.contactUnblocked(.bare(bobJID)), accountID: accountID)

        #expect(service.blockList(for: accountID).map(\.jidString) == [bobLaptop.description])
        #expect(service.contact(jidString: bobJID.description, accountID: accountID)?.isBlocked == false)
        await accountService.disconnect(accountID: accountID)
    }
}
