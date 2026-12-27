import DuckoTestSupport
import Foundation
import Synchronization
import Testing
@testable import DuckoCore
@testable import DuckoMedia
@testable import DuckoXMPP

/// Calls with the real engine, whose audio is a program.
struct WebRTCCallSessionTests {
    private static let direct = CallNetworkAccess(servers: [], allowsDirectConnection: true)

    /// Every method that takes or makes a description.
    private func outcomes(of session: WebRTCCallSession) async -> [String: CallMediaError] {
        let steps: [(String, () async throws -> Void)] = [
            ("offer", { _ = try await session.makeOffer(restartingICE: false) }),
            ("remote offer", { try await session.apply(offer: "v=0") }),
            ("answer", { _ = try await session.makeAnswer() }),
            ("remote answer", { try await session.apply(answer: "v=0") }),
            ("roll back", { try await session.rollBack() }),
            ("candidate", { try await session.addCandidate(CallICECandidate(contentName: "0", line: "candidate:1 1 udp 1 192.0.2.1 9 typ host")) })
        ]
        var errors: [String: CallMediaError] = [:]
        for (name, step) in steps {
            do {
                try await step()
            } catch {
                errors[name] = error as? CallMediaError
            }
        }
        return errors
    }

    // MARK: - Calls

    @Test(arguments: [true, false])
    func `two sides hear each other, and muting silences one of them`(isBundled: Bool) async throws {
        let call = try await LoopbackCall(isBundled: isBundled)

        try await call.connect()
        try await call.expectTone()

        call.caller.session.setMuted(true)
        try await soon("Muting did not silence the caller") { (call.callee.audio.takePeak(of: 4800) ?? 9999) < 50 }
        call.caller.session.setMuted(false)
        try await call.expectTone()
        call.close()
    }

    @Test func `a restart of ICE has new credentials and keeps the call`() async throws {
        let call = try await LoopbackCall()
        try await call.connect()
        let found = Set(call.caller.candidates.compactMap { JingleICECandidate(sdp: $0.line)?.ufrag })

        try await call.connect(restartingICE: true)

        try await call.expectTone()
        #expect(found.count == 1)
        #expect(Set(call.caller.candidates.compactMap { JingleICECandidate(sdp: $0.line)?.ufrag }).count == 2)
        #expect(!call.caller.connectionStates.contains(.failed))
        call.close()
    }

    @Test(arguments: [true, false])
    func `a restart that was withdrawn by either side keeps the call and its credentials`(isCaller: Bool) async throws {
        let call = try await LoopbackCall()
        try await call.connect()
        let session = isCaller ? call.caller.session : call.callee.session
        func credentials(_ sdp: String) throws -> JingleICETransport.Credentials? {
            try JingleCallDescription(offer: sdp, author: .initiator).contents.first?.transport.credentials
        }

        let before = try await credentials(session.makeOffer(restartingICE: false))
        try await session.rollBack()
        let restarted = try await credentials(session.makeOffer(restartingICE: true))
        try await session.rollBack()
        let after = try await credentials(session.makeOffer(restartingICE: false))
        try await session.rollBack()

        #expect(before != restarted)
        #expect(before == after)
        try await call.expectTone()
        call.close()
    }

    /// Changes that make a description unusable.
    static let damages: [(name: String, change: @Sendable (String) -> String)] = [
        ("no SDP", { _ in "nonsense" }),
        ("another content", { $0.replacing("a=mid:0", with: "a=mid:other") }),
        ("no fingerprint", { $0.components(separatedBy: "\r\n").filter { !$0.hasPrefix("a=fingerprint") }.joined(separator: "\r\n") }),
        ("no credentials", { $0.components(separatedBy: "\r\n").filter { !$0.hasPrefix("a=ice-") }.joined(separator: "\r\n") }),
        ("no codec", { $0.replacing(/a=rtpmap:.*\r\n/, with: "").replacing(/m=audio (\d+) (\S+) .*\r\n/) { "m=audio \($0.1) \($0.2) 126\r\na=rtpmap:126 unknown/8000\r\n" } })
    ]

    @Test(arguments: damages.map(\.name))
    func `an offer the engine refuses leaves the call as it was`(name: String) async throws {
        let call = try await LoopbackCall()
        try await call.connect()
        let damage = try #require(Self.damages.first { $0.name == name }).change
        let offer = try await call.caller.session.makeOffer(restartingICE: true)
        try await call.caller.session.rollBack()

        await #expect(throws: CallMediaError.self) { try await call.callee.session.apply(offer: damage(offer)) }

        try await call.expectTone()
        try await call.connect(restartingICE: true)
        try await call.expectTone()
        call.close()
    }

    @Test(arguments: damages.map(\.name))
    func `an answer the engine refuses leaves the offer open`(name: String) async throws {
        let call = try await LoopbackCall()
        let damage = try #require(Self.damages.first { $0.name == name }).change
        let offer = try await call.caller.session.makeOffer(restartingICE: false)
        try await call.callee.session.apply(offer: offer)
        let answer = try await call.callee.session.makeAnswer()

        await #expect(throws: CallMediaError.self) { try await call.caller.session.apply(answer: damage(answer)) }

        try await call.caller.session.apply(answer: answer)
        call.close()
    }

    @Test func `a candidate the engine cannot read is refused`() async throws {
        let call = try await LoopbackCall()
        try await call.connect()

        await #expect(throws: CallMediaError.self) {
            try await call.caller.session.addCandidate(CallICECandidate(contentName: "0", line: "candidate:nonsense"))
        }
        call.close()
    }

    // MARK: - Addresses

    @Test func `nothing can be described or found before the network is decided`() async throws {
        let side = try CallSide()

        let errors = await outcomes(of: side.session)

        #expect(errors.count == 6)
        #expect(errors.values.allSatisfy { if case .noNetwork = $0 { true } else { false } })
        #expect(side.candidates.isEmpty)
        side.session.close()
    }

    @Test func `without a direct connection and a relay no address is found`() async throws {
        let hidden = try CallSide()
        let open = try CallSide()
        try await hidden.session.useNetwork(CallNetworkAccess(servers: [], allowsDirectConnection: false))
        try await open.session.useNetwork(Self.direct)

        let offer = try await hidden.session.makeOffer(restartingICE: false)
        _ = try await open.session.makeOffer(restartingICE: false)

        // The one that may show its addresses began later and has found them.
        try await soon("The engine found no address") { !open.candidates.isEmpty }
        try await Task.sleep(for: .milliseconds(500))
        #expect(hidden.candidates.isEmpty)
        #expect(!offer.contains("candidate"))
        hidden.session.close()
        open.session.close()
    }

    @Test func `an offer repeats no address that was found before`() async throws {
        let call = try await LoopbackCall()
        try await call.connect()

        let offer = try await call.caller.session.makeOffer(restartingICE: false)

        #expect(!offer.contains("a=candidate"))
        call.close()
    }

    @Test func `the engine takes every kind of server there is, and fresh credentials later`() async throws {
        typealias Service = ExternalServicesModule.Service
        func servers(password: String) -> [CallICEServer] {
            let credentials = ExternalServicesModule.Credentials(username: "user", password: password, expires: nil)
            return [
                Service(type: .stun, host: "192.0.2.1", port: 3478, transport: .udp, credentials: nil),
                Service(type: .turn, host: "2001:db8::1", port: 3478, transport: .udp, credentials: credentials),
                Service(type: .turn, host: "turn.example.com", port: 3478, transport: .tcp, credentials: credentials),
                Service(type: .turns, host: "turn.example.com", port: 5349, transport: .tcp, credentials: credentials)
            ].compactMap(CallICEServer.init)
        }
        let side = try CallSide()

        try await side.session.useNetwork(CallNetworkAccess(servers: servers(password: "first"), allowsDirectConnection: false))
        try await side.session.useNetwork(CallNetworkAccess(servers: servers(password: "second"), allowsDirectConnection: false))

        #expect(try await side.session.serverPasswords().map { $0 ?? "" } == ["", "second", "second", "second"])
        side.session.close()
    }

    /// Fresh servers alone have the engine make new credentials with its next description.
    @Test func `servers that come with the answer to a restart ask for no other one`() async throws {
        let call = try await LoopbackCall()
        try await call.connect()
        let server = ExternalServicesModule.Service(type: .stun, host: "127.0.0.1", port: 9, transport: .udp, credentials: nil)

        try await call.connect(restartingICE: true, calleeServers: [#require(CallICEServer(server))])

        let ufrag = try await call.callee.session.paths().first?.own
        let offer = try await JingleCallDescription(offer: call.callee.session.makeOffer(restartingICE: false), author: .responder)
        #expect(try offer.ownCredentials().ufrag == ufrag)
        call.close()
    }

    // MARK: - Closing

    @Test(arguments: [0, 1, 2])
    func `closing ends the events and every later call, in any state and twice`(steps: Int) async throws {
        let side = try CallSide()
        if steps > 0 { try await side.session.useNetwork(Self.direct) }
        if steps > 1 { _ = try await side.session.makeOffer(restartingICE: false) }

        side.session.close()
        side.session.close()

        try await soon("The events go on") { side.eventsHaveEnded }
        let errors = await outcomes(of: side.session)
        #expect(errors.count == 6)
        #expect(errors.values.allSatisfy { if case .closed = $0 { true } else { false } })
        await #expect(throws: CallMediaError.self) { try await side.session.useNetwork(Self.direct) }
    }

    @Test func `closing fails a call the engine never answers`() async throws {
        let calls = EngineCalls()
        let hasBegun = Atomic(false)
        let call = Task {
            try await calls.perform { (_: @escaping @Sendable (Result<Void, any Error>) -> Void) in hasBegun.store(true, ordering: .relaxed) }
        }
        try await soon("The call did not begin") { hasBegun.load(ordering: .relaxed) }

        #expect(calls.close())

        let error = try await boundedFailure(of: call, timeout: arrivalTimeout)
        #expect(error is CallMediaError)
        await #expect(throws: CallMediaError.self) { try await calls.perform { $0(.success(())) } }
    }

    @Test func `audio that hangs keeps neither the sides from connecting nor the call from closing`() async throws {
        let script = UnitScript()
        script.hold(at: .configure)
        let call = try await LoopbackCall(calleeUnit: script)

        try await call.connect()
        try await soon("The unit does not hang") { script.waiting == .configure }
        call.close()

        try await soon("The engine still holds the audio") { !call.callee.session.audio.isInitialized }
        #expect(script.waiting == .configure)
        script.letGo()
        try await soon("The unit was not freed") { script.gone == 1 }
        #expect(script.starts == 0)
    }
}
