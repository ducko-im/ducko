import DuckoTestSupport
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoXMPP

private let peer = JingleInitiatorHarness.peer

/// One client of an account and the server it talks to, with the account's calls.
private struct CallStream {
    enum Start {
        /// A new session.
        case new
        /// A new session after the server refused to resume `previous`.
        case refusedResume(of: CallStream)
        /// The stream of `previous`, of which the server got all that was written. It sends `delivering` right behind its
        /// answer.
        case resumed(CallStream, delivering: String = "")
    }

    let mock = MockTransport()
    let client: XMPPClient
    let sm: StreamManagementModule
    private let connectTask: Task<Void, any Error>
    /// The events of the client, whose stream ends once its teardown is complete.
    private let events: Task<[XMPPEvent], Never>

    /// Starts signing in and plays the server until the session is there, without waiting for its setup.
    init(_ start: Start, calls: JingleCallSessions, answersEnable: Bool = true) async throws {
        let previous: CallStream? = switch start {
        case .new: nil
        case let .refusedResume(previous), let .resumed(previous, _): previous
        }
        let sm = StreamManagementModule(previousState: previous?.sm.resumeState)
        let client = XMPPClient(
            domain: "example.com", credentials: .init(username: "user", password: "pass"), transport: mock, requireTLS: false, allowsPLAIN: true
        )
        self.sm = sm
        self.client = client
        let callModule = JingleCallModule(sessions: calls)
        await client.register(sm)
        await client.addInterceptor(sm)
        await client.register(callModule)
        await client.register(JingleModule(callModule: callModule))
        self.connectTask = Task { try await client.connect(host: "example.com", port: 5222) }
        self.events = Task {
            var events: [XMPPEvent] = []
            for await event in client.events {
                events.append(event)
            }
            return events
        }
        switch start {
        case .new:
            await simulateNoTLSConnect(mock, postAuthFeatures: testFeaturesBindWithSM)
            await mock.waitForSent(count: 5)
            if answersEnable { await mock.simulateReceive("<enabled xmlns='urn:xmpp:sm:3' id='sm-resume-1' max='300'/>") }
        case .refusedResume:
            await simulateResumeFailConnect(mock)
        case let .resumed(previous, delivering):
            let received = await sentElements(on: previous.mock).count { ["iq", "message", "presence"].contains($0.name) && $0.child(named: "bind") == nil }
            await simulateResumeConnect(mock, resumeResponse: "<resumed xmlns='urn:xmpp:sm:3' previd='sm-resume-1' h='\(received)'/>\(delivering)")
        }
    }

    /// A client whose session is set up.
    static func connected(_ start: Start, calls: JingleCallSessions) async throws -> CallStream {
        let stream = try await CallStream(start, calls: calls)
        let result = try await boundedResult(of: stream.connectTask)
        try #require(result, "The session was not set up in time").get()
        return stream
    }

    /// Loses the connection and waits for the client to be done with it.
    func drop() async throws -> [XMPPEvent] {
        await mock.simulateDisconnect()
        let ended = try await boundedResult(of: events)
        return try #require(ended, "The client did not notice the lost connection").get()
    }

    /// What the calls sent through this client so far, in short.
    func steps() async -> [String] {
        await sentElements(on: mock).compactMap(callStep)
    }

    /// Waits until the calls sent as many steps as `steps` through this client, and expects them to be exactly those.
    func expectSteps(_ steps: [String], sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while await self.steps().count < steps.count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        await leaveTimeForUnwantedWork()
        #expect(await self.steps() == steps, sourceLocation: sourceLocation)
    }
}

private func isStep(_ step: String) -> @Sendable (String) -> Bool {
    { (try? stanza($0)).flatMap(callStep) == step }
}

enum JingleCallSendingTests {
    struct Order {
        private let calls = JingleCallSessions()

        @Test
        func `Candidates are written only after the offer`() async throws {
            let stream = try await CallStream.connected(.new, calls: calls)
            await stream.mock.blockSends(where: isStep("session-initiate"))

            try calls.placeCall("call-1")
            try calls.sendCandidates(CallFixtures.candidates(), of: "call-1")
            await stream.mock.waitForBlockedSend()

            try await stream.expectSteps(["propose"])
            await stream.mock.releaseBlockedSends()
            try await stream.expectSteps(["propose", "session-initiate", "transport-info"])
            await disconnectFast(stream.client)
        }

        @Test
        func `The goodbyes are written before the unavailable presence`() async throws {
            let stream = try await CallStream.connected(.new, calls: calls)
            try calls.placeCall("call-1")
            try await stream.expectSteps(["propose", "session-initiate"])

            calls.end("call-1", terminating: CallEndReason(.success), telling: .full(peer), [.finish(CallEndReason(.success))])
            await disconnectFast(stream.client)

            let sent = await sentElements(on: stream.mock).compactMap { $0.name == "presence" ? "presence" : callStep($0) }
            #expect(sent == ["propose", "session-initiate", "session-terminate", "finish", "presence"])
        }

        @Test
        func `A goodbye that cannot be written holds a disconnect for a second at most`() async throws {
            let clock = ManualClock()
            let calls = JingleCallSessions(timing: JingleCallTiming(sleep: { try await clock.sleep(for: $0) }))
            let stream = try await CallStream.connected(.new, calls: calls)
            await stream.mock.blockSends(where: isStep("retract"))
            calls.end("call-1", telling: .bare(peer.bareJID), [.retract(CallEndReason(.cancel))])
            await stream.mock.waitForBlockedSend()

            let disconnect = Task { await disconnectFast(stream.client) }
            try await eventually { clock.pendingCount == 1 }
            clock.advance(by: .seconds(1))

            #expect(try await boundedResult(of: disconnect) != nil)
            #expect(await sentElements(on: stream.mock).contains { $0.name == "presence" })
        }
    }

    /// What each side of a call reads once the connection dropped and came back.
    struct Resume {
        private let calls = JingleCallSessions()

        @Test
        func `An offer and its candidates made while offline go out once and in order`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            _ = calls.propose([.audio], id: "call-1", to: peer.bareJID)
            try await first.expectSteps(["propose"])
            _ = try await first.drop()

            try calls.startSession("call-1", with: peer, offering: CallFixtures.offer(), policy: .all)
            try calls.sendCandidates(CallFixtures.candidates(), of: "call-1")
            let second = try await CallStream.connected(.resumed(first), calls: calls)

            try await second.expectSteps(["session-initiate", "transport-info"])
            await disconnectFast(second.client)
        }

        /// The write hangs for good, as one on a dead connection can, so only stream management repeats the offer.
        @Test
        func `An offer accepted before the drop is repeated once, before what the outage brought`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            await first.mock.blockSends(where: isStep("session-initiate"))
            try calls.placeCall("call-1")
            await first.mock.waitForBlockedSend()
            _ = try await first.drop()

            try calls.sendCandidates(CallFixtures.candidates(), of: "call-1")
            let second = try await CallStream.connected(.resumed(first), calls: calls)

            try await second.expectSteps(["session-initiate", "transport-info"])
            await disconnectFast(second.client)
        }

        @Test
        func `An offer that was written is not repeated, and a hang-up drops the candidates of the outage`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            try calls.placeCall("call-1")
            try await first.expectSteps(["propose", "session-initiate"])
            _ = try await first.drop()

            try calls.sendCandidates(CallFixtures.candidates(), of: "call-1")
            calls.end("call-1", terminating: CallEndReason(.success), telling: .full(peer), [.finish(CallEndReason(.success))])
            let second = try await CallStream.connected(.resumed(first), calls: calls)

            try await second.expectSteps(["session-terminate", "finish"])
            await disconnectFast(second.client)
        }

        @Test
        func `A hang-up drops only its own call's stanzas and keeps the others in order`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            try calls.placeCall("call-1")
            try calls.placeCall("call-2")
            try await first.expectSteps(["propose", "session-initiate", "propose", "session-initiate"])
            _ = try await first.drop()

            try calls.sendCandidates(CallFixtures.candidates(), of: "call-1")
            try calls.sendCandidates(CallFixtures.candidates(), of: "call-2")
            calls.end("call-1", terminating: CallEndReason(.success), telling: .full(peer), [])
            try calls.sendCandidates(CallFixtures.candidates(), of: "call-2")
            let second = try await CallStream.connected(.resumed(first), calls: calls)

            try await second.expectSteps(["transport-info", "session-terminate", "transport-info"])
            await disconnectFast(second.client)
        }

        @Test
        func `An offer right behind the resume finds no call that ended meanwhile`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            calls.proceed("call-1", to: peer, policy: .all)
            try await first.expectSteps(["proceed"])
            _ = try await first.drop()
            calls.end("call-1", telling: .full(peer), [.reject(CallEndReason(.decline)), .finish(CallEndReason(.success))])

            let offer = "<iq type='set' id='offer' from='\(peer)'><jingle xmlns='urn:xmpp:jingle:1' action='session-initiate' sid='call-1'>\(CallFixtures.content())</jingle></iq>"
            let second = try await CallStream.connected(.resumed(first, delivering: offer), calls: calls)

            try await second.expectSteps(["reject", "finish", "error"])
            let reply = await sentElements(on: second.mock).first { $0.attribute("id") == "offer" }
            #expect(reply?.child(named: "error")?.child(named: "unknown-session") != nil)
            await disconnectFast(second.client)
        }

        @Test
        func `A reply that arrives after the resume finds its request`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            try calls.placeCall("call-1")
            let offer = try await awaitSent(on: first.mock, matching: isStep("session-initiate"))
            let id = try #require(extractIQID(from: offer))
            _ = try await first.drop()

            let error = "<iq type='error' id='\(id)' from='\(peer)'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
            let second = try await CallStream.connected(.resumed(first, delivering: error), calls: calls)
            try await eventually { !calls.holds("call-1") }

            let events = try await second.drop()
            #expect(events.contains { if case .callSessionChanged(.ended(sid: "call-1", .failed)) = $0 { true } else { false } })
        }
    }

    struct NewSession {
        private let clock = ManualClock()
        private let calls: JingleCallSessions

        init() {
            let clock = clock
            self.calls = JingleCallSessions(timing: JingleCallTiming(now: { clock.now }))
        }

        @Test
        func `A hang-up of the outage reaches the peer as a message only`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            try calls.placeCall("call-1")
            try await first.expectSteps(["propose", "session-initiate"])
            _ = try await first.drop()

            calls.end("call-1", terminating: CallEndReason(.success), telling: .full(peer), [.finish(CallEndReason(.success))])
            let second = try await CallStream.connected(.refusedResume(of: first), calls: calls)

            try await second.expectSteps(["finish"])
            await disconnectFast(second.client)
        }

        @Test
        func `A session ends with its stream, while a call without one goes on`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            try calls.placeCall("running")
            _ = calls.propose([.audio], id: "proposed", to: peer.bareJID)
            calls.proceed("answered", to: peer, policy: .all)
            try await first.expectSteps(["propose", "session-initiate", "propose", "proceed"])
            _ = try await first.drop()

            let second = try await CallStream.connected(.refusedResume(of: first), calls: calls)

            #expect(["running", "proposed", "answered"].map(calls.holds) == [false, true, true])
            await disconnectFast(second.client)
        }

        /// A failed resume loses what stream management had queued, so the peer may have missed it.
        @Test(arguments: [(Duration.seconds(50), ["finish"]), (.seconds(70), [])])
        func `An ending from the last minute before the connection was lost for good is sent again, once`(age: Duration, repeated: [String]) async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            calls.end("call-1", telling: .full(peer), [.finish(CallEndReason(.success))])
            try await first.expectSteps(["finish"])
            clock.advance(by: age)
            _ = try await first.drop()
            clock.advance(by: .seconds(600))

            let second = try await CallStream.connected(.refusedResume(of: first), calls: calls)

            try await second.expectSteps(repeated)
            await disconnectFast(second.client)
        }

        /// A message waits for the session's setup, which never completes here.
        @Test
        func `A message no session took is sent once by the next one`() async throws {
            let first = try await CallStream(.new, calls: calls, answersEnable: false)
            _ = calls.propose([.audio], id: "call-1", to: peer.bareJID)
            await leaveTimeForUnwantedWork()
            _ = try await first.drop()
            #expect(await first.steps().isEmpty)

            let second = try await CallStream.connected(.new, calls: calls)

            try await second.expectSteps(["propose"])
            await disconnectFast(second.client)
        }
    }

    /// Calls that end before the peer learned of them, or of their session.
    struct NeverSent {
        private let calls = JingleCallSessions()

        @Test
        func `Cancelling a call whose proposal never left sends nothing`() async throws {
            _ = calls.propose([.audio], id: "call-1", to: peer.bareJID)
            calls.end("call-1", telling: .bare(peer.bareJID), [.retract(CallEndReason(.cancel))])
            _ = calls.propose([.audio], id: "call-2", to: peer.bareJID)

            let stream = try await CallStream.connected(.new, calls: calls)

            try await stream.expectSteps(["propose"])
            await disconnectFast(stream.client)
        }

        @Test
        func `A session whose offer never left is retracted, since the peer knows no session to terminate`() async throws {
            let first = try await CallStream.connected(.new, calls: calls)
            _ = calls.propose([.audio], id: "call-1", to: peer.bareJID)
            try await first.expectSteps(["propose"])
            _ = try await first.drop()

            try calls.startSession("call-1", with: peer, offering: CallFixtures.offer(), policy: .all)
            calls.end("call-1", terminating: CallEndReason(.success), telling: .full(peer), [.finish(CallEndReason(.success))])
            let second = try await CallStream.connected(.resumed(first), calls: calls)

            try await second.expectSteps(["retract", "finish"])
            await disconnectFast(second.client)
        }

        /// The proposal is on offer to the client when the call ends, and then the client refuses it.
        @Test
        func `A proposal refused after its call was cancelled takes the cancel with it`() async throws {
            let first = try await CallStream(.new, calls: calls, answersEnable: false)
            _ = calls.propose([.audio], id: "call-1", to: peer.bareJID)
            await leaveTimeForUnwantedWork()
            calls.end("call-1", telling: .bare(peer.bareJID), [.retract(CallEndReason(.cancel))])
            _ = try await first.drop()
            _ = calls.propose([.audio], id: "call-2", to: peer.bareJID)

            let second = try await CallStream.connected(.new, calls: calls)

            try await second.expectSteps(["propose"])
            await disconnectFast(second.client)
        }
    }

    /// For a moment around a reconnect the account has two clients.
    struct TwoClients {
        /// A client that takes or refuses a stanza only when told to.
        private final class HeldClient: Sendable {
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            private let accepted = OSAllocatedUnfairLock(initialState: [String]())
            private let accepts: Bool

            init(accepts: Bool) {
                self.accepts = accepts
            }

            var acceptedSteps: [String] {
                accepted.withLock { $0 }
            }

            var context: ModuleContext {
                makeStubModuleContext(sendStanza: { [self] stanza, onAccepted in
                    await entered.signal()
                    await release.wait()
                    guard accepts else { throw XMPPClientError.notConnected }
                    onAccepted?()
                    accepted.withLock { $0.append(callStep(stanza.element) ?? "") }
                })
            }
        }

        @Test(arguments: [true, false])
        func `A stanza the old client still has on offer goes out through one of them only`(oldAccepts: Bool) async throws {
            let calls = JingleCallSessions()
            let old = HeldClient(accepts: oldAccepts)
            let sent = OSAllocatedUnfairLock(initialState: [String]())
            calls.connect("old", context: old.context, resumed: false)
            _ = calls.propose([.audio], id: "call-1", to: peer.bareJID)
            await old.entered.wait()

            calls.connect("new", context: makeStubModuleContext(sendStanza: { stanza, onAccepted in
                onAccepted?()
                sent.withLock { $0.append(callStep(stanza.element) ?? "") }
            }), resumed: false)
            calls.ring("call-2", to: peer)
            await leaveTimeForUnwantedWork()
            #expect(sent.withLock { $0 }.isEmpty)
            await old.release.signal()

            try await eventually { sent.withLock { $0 }.last == "ringing" }
            #expect(old.acceptedSteps + sent.withLock { $0 } == ["propose", "ringing"])
        }
    }
}
