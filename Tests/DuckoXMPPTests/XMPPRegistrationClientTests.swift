import DuckoTestSupport
import Testing
@testable import DuckoXMPP

struct XMPPRegistrationClientTests {
    @Test(arguments: [false, true])
    func `pre-auth operation closes its transport after success`(register: Bool) async throws {
        let transport = MockTransport()
        let task = registrationTask(transport: transport, register: register)
        do {
            try await negotiate(transport)
            let request = try await awaitOutgoingIQ(on: transport, type: register ? .set : .get, namespace: XMPPNamespaces.register) { _ in true }
            if register {
                #expect(request.xml.contains("<username>new-user</username>"))
            }
            await transport.simulateReceive("<iq type='result' id='\(request.id)'><query xmlns='jabber:iq:register'><username/><password/></query></iq>")
        } catch {
            task.cancel()
            await transport.disconnect()
            _ = await task.result
            throw error
        }
        let form = try await task.value
        if !register {
            #expect(form?.legacyFields.map(\.name) == ["username", "password"])
        }
        #expect(await transport.disconnectCount == 1)
        #expect(await transport.isConnected == false)
        #expect(await transport.tlsServerName == "example.com")
    }

    @Test(arguments: [false, true])
    func `partial connect failure releases the registration transport`(register: Bool) async {
        let transport = MockTransport()
        await transport.failNextConnect(XMPPClientError.connectionFailed("fixture"), afterOpening: true)
        let task = registrationTask(transport: transport, register: register)
        await #expect(throws: XMPPClientError.self) { try await task.value }
        #expect(await transport.disconnectCount == 1)
        #expect(await transport.isConnected == false)
    }

    @Test(arguments: [false, true])
    func `invalid registration domain never opens a transport`(register: Bool) async {
        let transport = MockTransport()
        let task = registrationTask(transport: transport, register: register, domain: "bad domain.example")
        await #expect(throws: XMPPRegistrationClient.RegistrationClientError.self) { try await task.value }
        #expect(await transport.connectedHost == nil)
        #expect(await transport.disconnectCount == 0)
    }

    @Test(arguments: [false, true], [false, true])
    func `registration cancellation releases the transport during negotiation or response wait`(register: Bool, afterTLS: Bool) async throws {
        let transport = MockTransport()
        let task = registrationTask(transport: transport, register: register)
        do {
            if afterTLS {
                try await negotiate(transport)
                _ = try await awaitOutgoingIQ(on: transport, type: register ? .set : .get, namespace: XMPPNamespaces.register) { _ in true }
            } else {
                try await awaitSent(on: transport) { $0.hasPrefix("<?xml") || $0.hasPrefix("<stream:stream") }
            }
        } catch {
            task.cancel()
            await transport.disconnect()
            _ = await task.result
            throw error
        }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(await transport.disconnectCount == 1)
        #expect(await transport.isConnected == false)
    }

    @Test(arguments: [false, true])
    func `registration rejection preserves operation-specific errors and closes transport`(register: Bool) async throws {
        let transport = MockTransport()
        let task = registrationTask(transport: transport, register: register)
        do {
            try await negotiate(transport)
            let request = try await awaitOutgoingIQ(on: transport, type: register ? .set : .get, namespace: XMPPNamespaces.register) { _ in true }
            await transport.simulateReceive("<iq type='error' id='\(request.id)'><error type='cancel'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>")
        } catch {
            task.cancel()
            await transport.disconnect()
            _ = await task.result
            throw error
        }
        let error = await #expect(throws: XMPPRegistrationClient.RegistrationClientError.self) { try await task.value }
        if register {
            guard case let .registrationFailed(text) = error else {
                Issue.record("Expected registration rejection")
                return
            }
            #expect(text == "The username is already taken")
        } else {
            guard case .unexpectedResponse = error else {
                Issue.record("Expected invalid form response")
                return
            }
        }
        #expect(await transport.disconnectCount == 1)
        #expect(await transport.isConnected == false)
    }

    @Test
    func `form and registration go out on one connection with distinct ids`() async throws {
        let transport = MockTransport()
        let task = Task {
            let session = try await openSession(on: transport)
            let form = try await session.fetchForm()
            try await session.submit(.legacy(form.legacyFields.map { RegistrationModule.LegacyField(name: $0.name, value: "x") }))
            await session.close()
        }
        do {
            try await negotiate(transport)
            let get = try await awaitOutgoingIQ(on: transport, type: .get, namespace: XMPPNamespaces.register) { _ in true }
            // A reply to another request is not the form.
            await transport.simulateReceive("<iq type='result' id='other'/>")
            await transport.simulateReceive("<iq type='result' id='\(get.id)'><query xmlns='jabber:iq:register'><username/><nick/></query></iq>")
            let set = try await awaitOutgoingIQ(on: transport, type: .set, namespace: XMPPNamespaces.register) { _ in true }
            #expect(set.id != get.id)
            #expect(set.xml.contains("<nick>x</nick>"))
            await transport.simulateReceive("<iq type='result' id='\(set.id)'/>")
        } catch {
            task.cancel()
            await transport.disconnect()
            _ = await task.result
            throw error
        }
        try await task.value
        #expect(await transport.connectCount == 1)
        #expect(await transport.disconnectCount == 1)
    }

    @Test
    func `a registration after the server closed the stream asks to start over without reconnecting`() async throws {
        let transport = MockTransport()
        let session = try await negotiatedSession(on: transport)
        await transport.simulateReceive("</stream:stream>")

        let error = await #expect(throws: XMPPRegistrationClient.RegistrationClientError.self) {
            try await session.submit(.legacy([RegistrationModule.LegacyField(name: "username", value: "new-user")]))
        }
        guard case .connectionClosed = error else {
            Issue.record("Expected connectionClosed, got \(String(describing: error))")
            return
        }
        await session.close()
        #expect(await transport.connectCount == 1)
        #expect(await transport.isConnected == false)
    }

    @Test(arguments: [false, true])
    func `requests made while another is being written or awaits its reply fail at once, send nothing, and leave the first to finish`(
        whileWriting: Bool
    ) async throws {
        let transport = MockTransport()
        let session = try await negotiatedSession(on: transport)
        let fetch: Task<RegistrationModule.RegistrationForm, any Error>
        if whileWriting {
            await transport.blockSends { $0.contains(XMPPNamespaces.register) && $0.contains("type=\"get\"") }
            fetch = Task { try await session.fetchForm() }
            try #require(try await boundedOutcome { await transport.waitForBlockedSend() } != nil)
        } else {
            fetch = try await pendingFormFetch(on: session, transport: transport)
        }
        // Without the busy check, the registration would fail at its send rather than read the form's reply.
        await transport.failNextSend(matching: "type=\"set\"", error: XMPPClientError.sendFailed("fixture"))

        // The second submit checks that rejecting the first submit left the fetch marked as under way.
        for _ in 1 ... 2 {
            let submitting = Task {
                try await session.submit(.legacy([RegistrationModule.LegacyField(name: "username", value: "new-user")]))
            }
            let error = try await boundedFailure(of: submitting)
            guard case .exchangeInProgress? = error as? XMPPRegistrationClient.RegistrationClientError else {
                Issue.record("Expected exchangeInProgress, got \(String(describing: error))")
                await transport.releaseBlockedSends()
                await session.close()
                _ = await fetch.result
                return
            }
        }
        await transport.releaseBlockedSends()

        let request = try await awaitOutgoingIQ(on: transport, type: .get, namespace: XMPPNamespaces.register) { _ in true }
        await transport.simulateReceive("<iq type='result' id='\(request.id)'><query xmlns='jabber:iq:register'><username/></query></iq>")
        let form = try await fetch.value
        #expect(form.legacyFields.map(\.name) == ["username"])
        await session.close()
    }

    @Test
    func `closing the session ends a request waiting for its reply, and one made while it closes reports the closed connection`() async throws {
        // A server that never answers the close, so only the disconnect can end the pending fetch.
        let transport = MockTransport(repliesToStreamClose: false)
        let session = try await negotiatedSession(on: transport)
        let fetch = try await pendingFormFetch(on: session, transport: transport)
        await transport.blockSends { $0.hasPrefix("</stream:stream>") }

        let closing = Task { await session.close() }
        try #require(try await boundedOutcome { await transport.waitForBlockedSend() } != nil)
        let submitting = Task {
            try await session.submit(.legacy([RegistrationModule.LegacyField(name: "username", value: "new-user")]))
        }
        let duringClose = try await boundedFailure(of: submitting)
        await transport.releaseBlockedSends()
        await closing.value

        guard case .connectionClosed? = duringClose as? XMPPRegistrationClient.RegistrationClientError else {
            Issue.record("Expected connectionClosed for the request made while closing, got \(String(describing: duringClose))")
            _ = await fetch.result
            return
        }
        let error = try await boundedFailure(of: fetch)
        guard case .connectionClosed? = error as? XMPPRegistrationClient.RegistrationClientError else {
            Issue.record("Expected connectionClosed, got \(String(describing: error))")
            return
        }
    }

    @Test
    func `cancelling a request waiting for its reply ends it at once`() async throws {
        let transport = MockTransport()
        let session = try await negotiatedSession(on: transport)
        let fetch = try await pendingFormFetch(on: session, transport: transport)

        fetch.cancel()

        let error = try await boundedFailure(of: fetch)
        #expect(error is CancellationError)
        await session.close()
    }

    @Test(arguments: [(offer(["PLAIN", "OAUTHBEARER"]), true), (offer(["PLAIN"]), false)])
    func `A session reports whether the features after STARTTLS offer browser sign-in`(features: String, offered: Bool) async throws {
        let transport = MockTransport()
        let session = try await negotiatedSession(on: transport, postTLSFeatures: features)
        #expect(session.offersBrowserSignIn == offered)
        await session.close()
    }

    @Test
    func `Cancelling a session still connecting ends it with CancellationError and leaves the transport disconnected`() async throws {
        let transport = MockTransport()
        let entered = AsyncSemaphore()
        await transport.installConnectGate(entered: entered, release: AsyncSemaphore())
        let opening = Task { try await openSession(on: transport) }
        try #require(try await boundedOutcome { await entered.wait() } != nil)

        opening.cancel()

        let error = try await boundedFailure(of: opening)
        #expect(error is CancellationError)
        #expect(await transport.isConnected == false)
        #expect(await transport.disconnectCount == 1)
    }

    private func openSession(on transport: MockTransport, domain: String = "example.com") async throws -> RegistrationSession {
        try await RegistrationSession.open(domain: domain, host: "example.com", port: 5222, transport: transport)
    }

    /// A session on `transport` that has finished STARTTLS, ready for its first request.
    private func negotiatedSession(
        on transport: MockTransport, postTLSFeatures: String = testFeaturesNoTLS
    ) async throws -> RegistrationSession {
        let opening = Task { try await openSession(on: transport) }
        do {
            try await negotiate(transport, postTLSFeatures: postTLSFeatures)
        } catch {
            opening.cancel()
            await transport.disconnect()
            _ = await opening.result
            throw error
        }
        return try await opening.value
    }

    /// Starts fetching the form on `session` and returns once its request is on the wire.
    private func pendingFormFetch(
        on session: RegistrationSession, transport: MockTransport
    ) async throws -> Task<RegistrationModule.RegistrationForm, any Error> {
        let task = Task { try await session.fetchForm() }
        do {
            _ = try await awaitOutgoingIQ(on: transport, type: .get, namespace: XMPPNamespaces.register) { _ in true }
            return task
        } catch {
            task.cancel()
            await session.close()
            _ = await task.result
            throw error
        }
    }

    private func registrationTask(
        transport: MockTransport, register: Bool, domain: String = "example.com"
    ) -> Task<RegistrationModule.RegistrationForm?, any Error> {
        Task {
            guard register else {
                return try await fetchRegistrationForm(domain: domain, host: "example.com", transport: transport)
            }
            let session = try await openSession(on: transport, domain: domain)
            do {
                try await session.submit(.legacy([
                    RegistrationModule.LegacyField(name: "username", value: "new-user"),
                    RegistrationModule.LegacyField(name: "password", value: "secret")
                ]))
            } catch {
                await session.close()
                throw error
            }
            await session.close()
            return nil
        }
    }

    private func negotiate(_ transport: MockTransport, postTLSFeatures: String = testFeaturesNoTLS) async throws {
        try await awaitSent(on: transport) { $0.hasPrefix("<?xml") || $0.hasPrefix("<stream:stream") }
        await transport.simulateReceive(testServerStreamOpen)
        await transport.simulateReceive(testFeaturesWithTLS)
        try await awaitSent(on: transport) { $0.contains("<starttls") }
        // Clear before triggering the next phase so its stream opening cannot match the first one.
        await transport.clearSentBytes()
        await transport.simulateReceive(testProceed)
        try await awaitSent(on: transport) { $0.hasPrefix("<?xml") || $0.hasPrefix("<stream:stream") }
        await transport.simulateReceive(testServerStreamOpen)
        await transport.simulateReceive(postTLSFeatures)
    }

    @Test
    func `RegistrationClientError cases`() {
        let err1 = XMPPRegistrationClient.RegistrationClientError.connectionFailed("timeout")
        let err2 = XMPPRegistrationClient.RegistrationClientError.tlsNegotiationFailed
        let err3 = XMPPRegistrationClient.RegistrationClientError.registrationNotSupported
        let err4 = XMPPRegistrationClient.RegistrationClientError.registrationFailed("conflict")
        let err5 = XMPPRegistrationClient.RegistrationClientError.unexpectedResponse

        switch err1 {
        case let .connectionFailed(msg): #expect(msg == "timeout")
        case .tlsNegotiationFailed, .registrationNotSupported, .registrationFailed, .unexpectedResponse, .connectionClosed, .exchangeInProgress:
            Issue.record("Wrong case")
        }

        switch err2 {
        case .tlsNegotiationFailed: break
        case .connectionFailed, .registrationNotSupported, .registrationFailed, .unexpectedResponse, .connectionClosed, .exchangeInProgress:
            Issue.record("Wrong case")
        }

        switch err3 {
        case .registrationNotSupported: break
        case .connectionFailed, .tlsNegotiationFailed, .registrationFailed, .unexpectedResponse, .connectionClosed, .exchangeInProgress:
            Issue.record("Wrong case")
        }

        switch err4 {
        case let .registrationFailed(msg): #expect(msg == "conflict")
        case .connectionFailed, .tlsNegotiationFailed, .registrationNotSupported, .unexpectedResponse, .connectionClosed, .exchangeInProgress:
            Issue.record("Wrong case")
        }

        switch err5 {
        case .unexpectedResponse: break
        case .connectionFailed, .tlsNegotiationFailed, .registrationNotSupported, .registrationFailed, .connectionClosed, .exchangeInProgress:
            Issue.record("Wrong case")
        }
    }

    @Test(arguments: [
        (XMPPStanzaError?.none, "The server gave no reason"),
        (XMPPStanzaError(errorType: .cancel, condition: .conflict), "The username is already taken"),
        (XMPPStanzaError(errorType: .cancel, condition: .conflict, text: "Name reserved"), "Name reserved"),
        (XMPPStanzaError(errorType: .cancel, condition: .conflict, text: "  "), "The username is already taken"),
        (XMPPStanzaError(errorType: .modify, condition: .notAcceptable), "The recipient does not accept this request")
    ])
    func `Registration failure text reads the stanza error`(error: XMPPStanzaError?, expected: String) {
        #expect(XMPPRegistrationClient.registrationFailureText(error) == expected)
    }

    @Test
    func `Registration STARTTLS reopens the stream after the upgrade`() async throws {
        let mock = MockTransport()
        let connection = XMPPConnection(transport: mock)
        let negotiation = try await startNegotiation(on: connection)

        await mock.waitForSent(count: 1) // stream opening
        await mock.simulateReceive(testServerStreamOpen)
        await mock.simulateReceive(testFeaturesWithTLS)
        await mock.waitForSent(count: 2) // starttls element
        await mock.simulateReceive(testProceed)
        await mock.waitForSent(count: 3) // post-TLS stream opening
        await mock.simulateReceive(testServerStreamOpen)
        await mock.simulateReceive(testFeaturesNoTLS)

        _ = try await negotiation.value
        let isTLS = await mock.isTLSUpgraded
        #expect(isTLS)

        await connection.disconnect()
    }

    @Test
    func `Registration treats a proceed without the TLS namespace as a refusal`() async throws {
        let mock = MockTransport()
        let connection = XMPPConnection(transport: mock)
        let negotiation = try await startNegotiation(on: connection)

        await mock.waitForSent(count: 1) // stream opening
        await mock.simulateReceive(testServerStreamOpen)
        await mock.simulateReceive(testFeaturesWithTLS)
        await mock.waitForSent(count: 2) // starttls element
        await mock.simulateReceive("<proceed/>")

        let error = await #expect(throws: XMPPRegistrationClient.RegistrationClientError.self) {
            try await negotiation.value
        }
        guard case .tlsNegotiationFailed = error else {
            Issue.record("Expected tlsNegotiationFailed, got \(String(describing: error))")
            return
        }
        let isTLS = await mock.isTLSUpgraded
        #expect(!isTLS)

        await connection.disconnect()
    }

    @Test(arguments: [String?.none, "alice@example.com"])
    func `Registration names the account only in the header after STARTTLS, and returns that stream's features`(from: String?) async throws {
        let mock = MockTransport()
        let connection = XMPPConnection(transport: mock)
        let negotiation = try await startNegotiation(on: connection, from: from)

        await mock.waitForSent(count: 1) // stream opening
        await mock.simulateReceive(testServerStreamOpen)
        await mock.simulateReceive(testFeaturesWithTLS)
        await mock.waitForSent(count: 2) // starttls element
        await mock.simulateReceive(testProceed)
        await mock.waitForSent(count: 3) // post-TLS stream opening
        await mock.simulateReceive(testServerStreamOpen)
        await mock.simulateReceive(offer(["OAUTHBEARER"]))

        let features = try await negotiation.value
        let sent = await mock.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        #expect(!sent[0].contains("from="))
        #expect(sent[2].contains("from=") == (from != nil))
        if let from {
            #expect(sent[2].contains("from=\"\(from)\""))
        }
        #expect(features.child(named: "starttls", namespace: XMPPNamespaces.tls) == nil)
        #expect(SASLAuthenticator.parseMechanisms(features).contains("OAUTHBEARER"))

        await connection.disconnect()
    }

    @Test
    func `Registration over direct TLS names the account in its first header and returns its features`() async throws {
        let mock = MockTransport()
        let connection = XMPPConnection(transport: mock)
        try await connection.connectWithTLS(host: "example.com", port: 5223, serverName: "example.com")
        let reader = EventReader(connection.events)
        let negotiation = Task {
            try await XMPPRegistrationClient.negotiateStream(
                connection: connection, reader: reader, domain: "example.com", serverName: "example.com", from: "alice@example.com"
            )
        }

        await mock.waitForSent(count: 1) // stream opening
        await mock.simulateReceive(testServerStreamOpen)
        await mock.simulateReceive(offer(["OAUTHBEARER"]))

        let features = try await negotiation.value
        #expect(await String(decoding: mock.sentBytes[0], as: UTF8.self).contains("from=\"alice@example.com\""))
        #expect(SASLAuthenticator.parseMechanisms(features).contains("OAUTHBEARER"))

        await connection.disconnect()
    }

    private func startNegotiation(on connection: XMPPConnection, from: String? = nil) async throws -> Task<XMLElement, any Error> {
        try await connection.connect(host: "example.com", port: 5222)
        let reader = EventReader(connection.events)
        return Task {
            try await XMPPRegistrationClient.negotiateStream(
                connection: connection, reader: reader, domain: "example.com", serverName: "example.com", from: from
            )
        }
    }

    @Test
    func `Retrieving a form for a domain with no A-label fails closed`() async {
        // The IDNA guard throws before any network I/O (a space is not LDH, so no A-label).
        await #expect(throws: XMPPRegistrationClient.RegistrationClientError.self) {
            _ = try await fetchRegistrationForm(domain: "bad domain.example")
        }
    }
}
