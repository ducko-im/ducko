import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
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

    /// Another device can block an address right after the server answered. A load that stored its answer outside the
    /// order of the stanzas would drop the push only in some rounds, so there are several.
    @Test
    func `A block pushed right behind a refreshed list stays in it`() async throws {
        let round = OSAllocatedUnfairLock(initialState: 0)
        let session = try await BlockingSession { id in
            let number = round.withLock { $0 }
            return "<iq type='result' id='\(id)'><blocklist xmlns='urn:xmpp:blocking'><item jid='spam-\(number)@example.com'/></blocklist></iq>"
                + "<iq type='set' id='push-\(number)'><block xmlns='urn:xmpp:blocking'><item jid='troll-\(number)@example.com'/></block></iq>"
        }

        for number in 1 ... 40 {
            round.withLock { $0 = number }
            let loaded = try await session.service.loadBlockList(accountID: session.accountID)
            #expect(loaded.map(\.jidString).contains("spam-\(number)@example.com"))
            try await eventually {
                session.service.blockList(for: session.accountID).map(\.jidString) == ["spam-\(number)@example.com", "troll-\(number)@example.com"]
            }
        }
        await session.disconnect()
    }

    /// The account still counts as connected while its client is torn down, so the load stores what it reads then.
    @Test
    func `A list answered just before the connection ends is the one returned`() async throws {
        let isRefresh = OSAllocatedUnfairLock(initialState: false)
        let resumedAfterTeardown = OSAllocatedUnfairLock(initialState: false)
        let tornDown = DispatchSemaphore(value: 0)
        let session = try await BlockingSession { id in
            guard isRefresh.withLock({ $0 }) else {
                return "<iq type='result' id='\(id)'><blocklist xmlns='urn:xmpp:blocking'><item jid='earlier@example.com'/></blocklist></iq>"
            }
            // The service resumes on the main actor, which stays busy until the client has told its modules.
            DispatchQueue.main.async {
                let result = tornDown.wait(timeout: .now() + 5)
                resumedAfterTeardown.withLock { $0 = result == .success }
            }
            return "<iq type='result' id='\(id)'><blocklist xmlns='urn:xmpp:blocking'><item jid='spam@example.com'/></blocklist></iq></stream:stream>"
        }
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await session.transport.installDisconnectGate(entered: entered, release: release)
        Task.detached {
            await entered.wait()
            tornDown.signal()
        }
        defer { Task { await release.signal() } }
        isRefresh.withLock { $0 = true }

        let loaded = try await session.service.loadBlockList(accountID: session.accountID)

        #expect(resumedAfterTeardown.withLock { $0 })
        #expect(loaded.map(\.jidString) == ["spam@example.com"])
        await release.signal()
        await session.disconnect()
    }

    /// Each contact's mark is stored on its own, Alice's first, so a push can arrive during a write or between two.
    @Test(arguments: ["alice@example.com", "bob@example.com"])
    func `An unblock pushed while a list's marks are being stored leaves its contact unblocked`(unblocked: String) async throws {
        let store = MockPersistenceStore()
        let fixture = RosterServiceFixture(store: store)
        let accountID = UUID()
        let unblockedJID = try #require(BareJID.parse(unblocked))
        let jids = try [#require(BareJID.parse("alice@example.com")), bobJID]
        await fixture.deliver(.snapshot(jids.map { RosterItem(jid: $0, subscription: .both) }), accountID: accountID)
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        await store.installContactWriteGate(entered: entered, release: release)
        let load = Task { @MainActor in
            await fixture.service.handleEvent(.blockListLoaded(jids.map(JID.bare)), accountID: accountID)
        }
        await entered.wait()

        await fixture.service.handleEvent(.contactUnblocked(.bare(unblockedJID)), accountID: accountID)
        await release.signal()
        await load.value

        let blocked = jids.filter { $0 != unblockedJID }
        #expect(await store.contacts.filter(\.isBlocked).map(\.jid) == blocked)
        #expect(jids.filter { fixture.service.contact(jidString: $0.description, accountID: accountID)?.isBlocked == true } == blocked)
    }

    /// Another client can block an address and clear the list at once. The server's two pushes are then handled side by
    /// side, and the first still waits for the stored contacts when the second finds nothing to change.
    @Test
    func `A block pushed right before the list is cleared leaves no mark`() async {
        let store = MockPersistenceStore()
        let fixture = RosterServiceFixture(store: store)
        let accountID = UUID()
        await fixture.deliver(.snapshot([RosterItem(jid: bobJID, subscription: .both)]), accountID: accountID)

        let block = Task { @MainActor in await fixture.service.handleEvent(.contactBlocked(.bare(bobJID)), accountID: accountID) }
        let clear = Task { @MainActor in await fixture.service.handleEvent(.blockListLoaded([]), accountID: accountID) }
        await block.value
        await clear.value

        #expect(fixture.service.blockList(for: accountID).isEmpty)
        #expect(await store.contacts.filter(\.isBlocked).isEmpty)
        #expect(fixture.service.contact(jidString: bobJID.description, accountID: accountID)?.isBlocked == false)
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
        let accountID = try await connectedAccountID(from: connectTask, on: accountService)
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

/// A signed-in account whose server answers each request for the block list with what `answer` makes of its id.
@MainActor
private struct BlockingSession {
    let transport = MockTransport()
    let environment: AppEnvironment
    let accountID: UUID

    var service: RosterService {
        environment.rosterService
    }

    init(answer: @escaping @Sendable (String) -> String) async throws {
        await transport.answerDiscoInfo(of: testJIDString)
        await transport.answerDiscoInfo(of: "example.com", features: [XMPPNamespaces.blocking])
        await transport.autoReply { stanza in
            guard stanza.contains("<blocklist") else { return nil }
            return extractIQID(from: stanza).map(answer)
        }
        let environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: MockCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ServiceDiscoveryModule(), BlockingModule()])
        )
        let connection = Task { @MainActor in
            try await environment.accountService.createAndConnect(jidString: testJIDString, password: "secret", host: "example.com", port: 5222)
        }
        await simulateNoTLSConnect(transport)
        self.environment = environment
        self.accountID = try await connectedAccountID(from: connection, on: environment.accountService)
    }

    func disconnect() async {
        await environment.accountService.disconnect(accountID: accountID)
    }
}
