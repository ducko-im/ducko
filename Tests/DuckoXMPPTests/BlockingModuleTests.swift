import DuckoTestSupport
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoXMPP

// MARK: - Helpers

/// Empty blocklist response for tests that don't need pre-loaded blocked JIDs.
private let emptyBlocklistResponse = "<iq type='result' id='{requestID}'><blocklist xmlns='urn:xmpp:blocking'/></iq>"

/// Answers the module's disco#info query to the server, listing the blocking feature when `supported`.
private func answerServerDiscoInfo(on mock: MockTransport, supported: Bool = true) async throws {
    let iqID = try await awaitOutgoingIQ(on: mock, type: .get, namespace: XMPPNamespaces.discoInfo) {
        $0.contains("to=\"example.com\"")
    }.id
    let feature = supported ? "<feature var='urn:xmpp:blocking'/>" : ""
    await mock.simulateReceive("<iq type='result' id='\(iqID)' from='example.com'><query xmlns='http://jabber.org/protocol/disco#info'>\(feature)</query></iq>")
}

/// Creates a connected client with BlockingModule registered.
private func makeConnectedClient(mock: MockTransport, blocklistResponse: String = emptyBlocklistResponse) async throws -> XMPPClient {
    let client = XMPPClient(
        domain: "example.com",
        credentials: .init(username: "user", password: "pass"),
        transport: mock, requireTLS: false, allowsPLAIN: true
    )
    await client.register(BlockingModule())

    try await withIQOperation(client: client, operation: {
        try await client.connect(host: "example.com", port: 5222)
    }, respond: {
        await simulateNoTLSConnect(mock)
        try await answerServerDiscoInfo(on: mock)
        let iqID = try await awaitOutgoingIQ(on: mock, type: .get, namespace: "urn:xmpp:blocking") {
            $0.contains("<blocklist")
        }.id
        await mock.simulateReceive(blocklistResponse.replacingOccurrences(of: "{requestID}", with: iqID))
    })

    return client
}

// MARK: - Tests

enum BlockingModuleTests {
    struct BlockListLoad {
        @Test
        func `Blocklist GET on connect parses bare and full JIDs and emits blockListLoaded`() async throws {
            let mock = MockTransport()

            let blocklistResponse = "<iq type='result' id='{requestID}'><blocklist xmlns='urn:xmpp:blocking'><item jid='spam@example.com'/><item jid='troll@example.com/laptop'/></blocklist></iq>"

            let client = XMPPClient(
                domain: "example.com",
                credentials: .init(username: "user", password: "pass"),
                transport: mock, requireTLS: false, allowsPLAIN: true
            )
            await client.register(BlockingModule())

            let eventsTask = Task {
                try await collectEvents(from: client) { event in
                    if case .blockListLoaded = event { return true }
                    return false
                }
            }

            defer { eventsTask.cancel() }
            try await withIQOperation(client: client, operation: {
                try await client.connect(host: "example.com", port: 5222)
            }, respond: {
                await simulateNoTLSConnect(mock)
                try await answerServerDiscoInfo(on: mock)
                let iqID = try await awaitOutgoingIQ(on: mock, type: .get, namespace: "urn:xmpp:blocking") {
                    $0.contains("<blocklist")
                }.id
                await mock.simulateReceive(blocklistResponse.replacingOccurrences(of: "{requestID}", with: iqID))
            })

            let events = try await eventsTask.value
            guard case let .blockListLoaded(jids) = events.last else {
                throw XMPPClientError.unexpectedStreamState("Expected blockListLoaded event")
            }
            let expected: [JID] = try [.bare(#require(BareJID.parse("spam@example.com"))), .full(#require(FullJID.parse("troll@example.com/laptop")))]
            #expect(jids == expected)

            let module = try #require(await client.module(ofType: BlockingModule.self))
            #expect(module.blockedJIDs == Set(expected))

            await disconnectFast(client)
        }

        @Test
        func `No block list request is sent when the server lacks blocking`() async throws {
            let mock = MockTransport()
            let client = XMPPClient(
                domain: "example.com",
                credentials: .init(username: "user", password: "pass"),
                transport: mock, requireTLS: false, allowsPLAIN: true
            )
            await client.register(BlockingModule())

            try await withIQOperation(client: client, operation: {
                try await client.connect(host: "example.com", port: 5222)
            }, respond: {
                await simulateNoTLSConnect(mock)
                try await answerServerDiscoInfo(on: mock, supported: false)
            })
            let module = try #require(await client.module(ofType: BlockingModule.self))
            let jid = try JID.bare(#require(BareJID.parse("spam@example.com")))
            await #expect(throws: BlockingModule.BlockingError.blockingNotSupported) {
                try await module.blockContact(jid: jid)
            }

            let sent = await mock.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(!sent.contains { $0.contains(XMPPNamespaces.blocking) && !$0.contains(XMPPNamespaces.discoInfo) })
            await disconnectFast(client)
        }
    }

    struct BlockUnblock {
        @Test
        func `blockContact sends correct IQ`() async throws {
            let mock = MockTransport()
            let client = try await makeConnectedClient(mock: mock)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            await mock.clearSentBytes()

            let jid = try JID.bare(#require(BareJID.parse("spam@example.com")))
            try await withIQOperation(client: client, operation: {
                try await module.blockContact(jid: jid)
            }, respond: {
                let request = try await awaitOutgoingIQ(on: mock, type: .set, namespace: "urn:xmpp:blocking") {
                    $0.contains("<block ") && $0.contains("spam@example.com")
                }
                #expect(request.xml.contains("<block xmlns=\"urn:xmpp:blocking\""))
                await mock.simulateReceive("<iq type='result' id='\(request.id)'/>")
            })
            await disconnectFast(client)
        }

        @Test
        func `unblockContact names exactly the given full JID`() async throws {
            let mock = MockTransport()
            let client = try await makeConnectedClient(mock: mock)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            await mock.clearSentBytes()

            let jid = try JID.full(#require(FullJID.parse("spam@example.com/bot")))
            try await withIQOperation(client: client, operation: {
                try await module.unblockContact(jid: jid)
            }, respond: {
                let request = try await awaitOutgoingIQ(on: mock, type: .set, namespace: "urn:xmpp:blocking") {
                    $0.contains("<unblock ") && $0.contains("spam@example.com")
                }
                #expect(request.xml.contains("<unblock xmlns=\"urn:xmpp:blocking\""))
                #expect(request.xml.contains("jid=\"spam@example.com/bot\""))
                await mock.simulateReceive("<iq type='result' id='\(request.id)'/>")
            })
            await disconnectFast(client)
        }
    }

    struct PushHandling {
        @Test
        func `Block push IQ updates blocked set and emits contactBlocked`() async throws {
            let mock = MockTransport()
            let client = try await makeConnectedClient(mock: mock)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            let eventsTask = Task {
                try await collectEvents(from: client) { event in
                    if case .contactBlocked = event { return true }
                    return false
                }
            }

            await mock.simulateReceive(
                "<iq type='set' id='push-1'><block xmlns='urn:xmpp:blocking'><item jid='spammer@example.com'/></block></iq>"
            )

            let events = try await eventsTask.value
            guard case let .contactBlocked(jid) = events.last else {
                throw XMPPClientError.unexpectedStreamState("Expected contactBlocked event")
            }
            #expect(jid.description == "spammer@example.com")
            #expect(module.blockedJIDs.contains(jid))

            await disconnectFast(client)
        }

        @Test
        func `Unblock push IQ updates blocked set and emits contactUnblocked`() async throws {
            let mock = MockTransport()

            let blocklistResponse = "<iq type='result' id='{requestID}'><blocklist xmlns='urn:xmpp:blocking'><item jid='spammer@example.com'/></blocklist></iq>"
            let client = try await makeConnectedClient(mock: mock, blocklistResponse: blocklistResponse)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            #expect(module.blockedJIDs.count == 1)

            let eventsTask = Task {
                try await collectEvents(from: client) { event in
                    if case .contactUnblocked = event { return true }
                    return false
                }
            }

            await mock.simulateReceive(
                "<iq type='set' id='push-2'><unblock xmlns='urn:xmpp:blocking'><item jid='spammer@example.com'/></unblock></iq>"
            )

            let events = try await eventsTask.value
            guard case let .contactUnblocked(jid) = events.last else {
                throw XMPPClientError.unexpectedStreamState("Expected contactUnblocked event")
            }
            #expect(jid.description == "spammer@example.com")
            #expect(!module.blockedJIDs.contains(jid))

            await disconnectFast(client)
        }

        @Test
        func `Block push from own bare JID is accepted`() async throws {
            let mock = MockTransport()
            let client = try await makeConnectedClient(mock: mock)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            let eventsTask = Task {
                try await collectEvents(from: client) { event in
                    if case .contactBlocked = event { return true }
                    return false
                }
            }

            await mock.simulateReceive(
                "<iq type='set' from='user@example.com' id='push-3'><block xmlns='urn:xmpp:blocking'><item jid='spammer@example.com'/></block></iq>"
            )

            _ = try await eventsTask.value
            #expect(module.blockedJIDs.map(\.description) == ["spammer@example.com"])

            await disconnectFast(client)
        }

        @Test(arguments: ["evil@attacker.com", "user@example.com/other", "@example.com"])
        func `Block push from any sender but own bare JID is rejected`(sender: String) async throws {
            let mock = MockTransport()
            let client = try await makeConnectedClient(mock: mock)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            let eventsTask = Task {
                try await collectEvents(from: client) { event in
                    if case .contactBlocked = event { return true }
                    return false
                }
            }

            await mock.simulateReceive(
                "<iq type='set' from='\(sender)' id='push-3'><block xmlns='urn:xmpp:blocking'><item jid='injected@evil.com'/></block></iq>"
            )
            await mock.simulateReceive(
                "<iq type='set' id='push-4'><block xmlns='urn:xmpp:blocking'><item jid='spammer@example.com'/></block></iq>"
            )

            let events = try await eventsTask.value
            guard case let .contactBlocked(jid) = events.last else {
                throw XMPPClientError.unexpectedStreamState("Expected contactBlocked event")
            }
            #expect(jid.description == "spammer@example.com")
            #expect(module.blockedJIDs == [jid])

            await disconnectFast(client)
        }

        /// Another client can unblock one device of a contact while the contact itself stays blocked.
        @Test
        func `An unblock naming a full JID removes only that entry`() async throws {
            let mock = MockTransport()
            let blocklistResponse = "<iq type='result' id='{requestID}'><blocklist xmlns='urn:xmpp:blocking'><item jid='spam@example.com'/><item jid='spam@example.com/bot'/></blocklist></iq>"
            let client = try await makeConnectedClient(mock: mock, blocklistResponse: blocklistResponse)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            let eventsTask = Task {
                try await collectEvents(from: client) { event in
                    if case .contactUnblocked = event { return true }
                    return false
                }
            }

            await mock.simulateReceive(
                "<iq type='set' id='push-5'><unblock xmlns='urn:xmpp:blocking'><item jid='spam@example.com/bot'/></unblock></iq>"
            )

            let events = try await eventsTask.value
            let device = try JID.full(#require(FullJID.parse("spam@example.com/bot")))
            guard case let .contactUnblocked(jid) = events.last, jid == device else {
                throw XMPPClientError.unexpectedStreamState("Expected contactUnblocked for the device")
            }
            #expect(module.blockedJIDs.map(\.description) == ["spam@example.com"])

            await disconnectFast(client)
        }
    }

    struct StreamResume {
        /// A module built for a resumed stream may not have loaded the list yet, so it cannot name the contacts an empty
        /// unblock frees.
        @Test
        func `An empty unblock on a resumed stream announces an empty block list`() throws {
            let module = BlockingModule()
            let events = OSAllocatedUnfairLock<[XMPPEvent]>(initialState: [])
            module.setUp(makeStubModuleContext(emitEvent: { event in events.withLock { $0.append(event) } }))

            _ = try module.handleIQ(XMPPIQ(element: stanza("<iq type='set' id='push-1'><unblock xmlns='urn:xmpp:blocking'/></iq>")))

            let emitted = events.withLock { $0 }
            guard emitted.count == 1, case let .blockListLoaded(jids) = emitted[0] else {
                Issue.record("Expected one blockListLoaded event, got \(emitted)")
                return
            }
            #expect(jids.isEmpty)
        }

        @Test
        func `A resume loads the block list without waiting for the answer`() async throws {
            let events = OSAllocatedUnfairLock<[XMPPEvent]>(initialState: [])
            let answered = AsyncSemaphore()
            let module = BlockingModule()
            module.setUp(makeStubModuleContext(
                sendIQ: { iq, onTerminal in
                    guard iq.childElement?.namespace == XMPPNamespaces.blocking else {
                        return try stanza("<query xmlns='\(XMPPNamespaces.discoInfo)'><feature var='\(XMPPNamespaces.blocking)'/></query>")
                    }
                    await answered.wait()
                    let reply = try XMPPIQ(element: stanza("<iq type='result' id='test-1'><blocklist xmlns='\(XMPPNamespaces.blocking)'><item jid='spam@example.com'/></blocklist></iq>"))
                    onTerminal?(.success(reply))
                    return reply.childElement
                },
                emitEvent: { event in events.withLock { $0.append(event) } }
            ))

            let resumed = try await boundedOutcome { try await module.handleResume() }
            #expect(resumed != nil)
            #expect(events.withLock { $0.isEmpty })
            await answered.signal()

            try await eventually { events.withLock { !$0.isEmpty } }
            let loaded = events.withLock { $0 }.compactMap { event -> [JID]? in
                if case let .blockListLoaded(jids) = event { jids } else { nil }
            }
            #expect(loaded.map { $0.map(\.description) } == [["spam@example.com"]])
            #expect(module.blockedJIDs.map(\.description) == ["spam@example.com"])
        }

        /// Another device can block or unblock right after the server answered. The app takes the list from the events. A
        /// reload that took up its answer outside the order of the stanzas would drop the push only in some rounds, so
        /// there are several.
        @Test(arguments: [("block", "troll@example.com", ["spam@example.com", "troll@example.com"]), ("unblock", "spam@example.com", [])])
        func `A push right behind a resume's block list changes that list`(action: String, jid: String, blocked: [String]) async throws {
            let mock = MockTransport()
            let client = try await makeConnectedClient(mock: mock)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            for round in 1 ... 20 {
                await mock.clearSentBytes()
                let changes = Task {
                    try await collectEvents(from: client) { event in
                        if case let .contactBlocked(jid) = event { jid.description == "last-\(round)@example.com" } else { false }
                    }
                }
                try await module.handleResume()
                let iqID = try await awaitOutgoingIQ(on: mock, type: .get, namespace: XMPPNamespaces.blocking) { $0.contains("<blocklist") }.id
                await mock.simulateReceive(
                    "<iq type='result' id='\(iqID)'><blocklist xmlns='urn:xmpp:blocking'><item jid='spam@example.com'/></blocklist></iq>"
                        + "<iq type='set' id='push-\(round)'><\(action) xmlns='urn:xmpp:blocking'><item jid='\(jid)'/></\(action)></iq>"
                        + "<iq type='set' id='last-\(round)'><block xmlns='urn:xmpp:blocking'><item jid='last-\(round)@example.com'/></block></iq>"
                )
                let announced = try await changes.value.compactMap { event -> String? in
                    switch event {
                    case .blockListLoaded: "list"
                    case let .contactBlocked(jid), let .contactUnblocked(jid): jid.description
                    default: nil
                    }
                }
                // The first round also collects the list announced on connect.
                #expect(announced.suffix(3) == ["list", jid, "last-\(round)@example.com"], "Round \(round)")
                #expect(Set(module.blockedJIDs.map(\.description)) == Set(blocked + ["last-\(round)@example.com"]), "Round \(round)")
            }

            await disconnectFast(client)
        }
    }

    struct DisconnectBehavior {
        /// A caller that resumes from its load while the client is torn down reads the list then.
        @Test
        func `The block list outlasts the session`() async throws {
            let mock = MockTransport()

            let blocklistResponse = "<iq type='result' id='{requestID}'><blocklist xmlns='urn:xmpp:blocking'><item jid='spam@example.com'/></blocklist></iq>"
            let client = try await makeConnectedClient(mock: mock, blocklistResponse: blocklistResponse)
            let module = try #require(await client.module(ofType: BlockingModule.self))

            await disconnectFast(client)

            #expect(module.blockedJIDs.map(\.description) == ["spam@example.com"])
        }
    }

    struct Features {
        @Test
        func `Does not advertise the server's blocking feature`() {
            #expect(!BlockingModule().features.contains(XMPPNamespaces.blocking))
        }
    }
}
