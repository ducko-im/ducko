import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private func relay(expiring expires: Date?, password: String = "secret") -> ExternalServicesModule.Service {
    ExternalServicesModule.Service(
        type: .turn, host: "turn.example.com", port: 3478, transport: .udp,
        credentials: ExternalServicesModule.Credentials(username: "user", password: password, expires: expires?.formatted(.iso8601))
    )
}

/// What becomes of calls while the media path or the chat connection breaks.
enum CallServiceReconnectTests {
    @MainActor
    struct Media {
        @Test
        func `a path that broke for five seconds is replaced, and the call goes on`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)

            await device.path(is: .disconnected)
            #expect(device.current?.isReconnecting == true)
            await device.pass(.seconds(4))
            #expect(device.sent.isEmpty)
            await device.pass(.seconds(1))
            #expect(device.sent == ["transport-info"])
            await device.path(is: .connected)

            #expect(device.current?.isReconnecting == false)
            await device.pass(.seconds(60))
            #expect(device.phase == .live)
        }

        @Test
        func `a path that comes back by itself is left alone`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)

            await device.path(is: .disconnected)
            await device.pass(.seconds(3))
            await device.path(is: .connected)
            await device.pass(.seconds(30))

            #expect(device.sent.isEmpty)
            #expect(device.phase == .live)
        }

        @Test
        func `one break gets one new path, and the next break another`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)

            await device.path(is: .failed)
            await device.path(is: .disconnected)
            await device.pass(.seconds(10))
            await device.path(is: .failed)
            #expect(device.sent == ["transport-info"])

            await device.path(is: .connected)
            #expect(device.media?.calls.count { $0 == .makeOffer(restartingICE: true) } == 1)
        }

        @Test
        func `a path that stays away for thirty seconds ends the call as lost`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)
            await device.pass(.seconds(10))
            await device.path(is: .failed)
            device.clearSent()

            await device.pass(.seconds(29))
            #expect(device.phase == .live)
            await device.pass(.seconds(1))

            #expect(device.sent == ["session-terminate connectivity-error", "finish connectivity-error"])
            #expect(device.row("in")?.ending == CallEnding(outcome: .answered, problem: .connectionLost, length: .seconds(40)))
        }

        @Test
        func `credentials that expired are asked for again before a new path is looked for`() async throws {
            let device = try CallDevice("alice@example.com/mac", contacts: [])
            device.accounts.services = [relay(expiring: device.date + .seconds(60))]
            try await device.call()
            try await device.connectCall("own-1")
            device.accounts.services = [relay(expiring: device.date + .seconds(600))]

            await device.pass(.seconds(30))
            await device.path(is: .failed)
            #expect(device.accounts.serviceRequests == 1)
            await device.path(is: .connected)
            await device.pass(.seconds(45))
            await device.path(is: .disconnected)
            await device.pass(.seconds(5))

            #expect(device.accounts.serviceRequests == 2)
            #expect(device.media?.networks.map(\.allowsDirectConnection) == [false, false])
        }

        @Test
        func `a path that comes back while the server is asked for its relays is left alone, and gets fresh credentials at the next break`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            device.accounts.services = [relay(expiring: device.date + .seconds(5))]
            try await CallStep.run.run(device)
            await device.pass(.seconds(10))
            let hold = AsyncSemaphore()
            device.accounts.servicesHold = hold
            await device.path(is: .failed)
            try #require(device.accounts.serviceRequests == 2)

            await device.path(is: .connected)
            device.accounts.services = [relay(expiring: device.date + .seconds(600), password: "fresh")]
            device.accounts.servicesHold = nil
            await hold.signal()
            await device.settle()

            #expect(device.sent.isEmpty)
            #expect(device.phase == .live)
            #expect(device.media?.networks.flatMap(\.servers).map(\.password) == ["secret"])

            let restart = device.media?.holdNextCall()
            await device.path(is: .failed)
            #expect(device.media?.calls.last == .makeOffer(restartingICE: true))
            #expect(device.media?.networks.last?.servers.map(\.password) == ["fresh"])
            await restart?.signal()
            await device.settle()
            #expect(device.sent == ["transport-info"])
        }

        /// A device outside the contact list in a call whose relay's credentials have expired.
        private func outdatedCall() async throws -> CallDevice {
            let device = try CallDevice("alice@example.com/mac", contacts: [])
            device.accounts.services = [relay(expiring: device.date + .seconds(60))]
            try await device.call()
            try await device.connectCall("own-1")
            await device.pass(.seconds(61))
            return device
        }

        @Test
        func `the peer's new path is looked for with fresh credentials, through the relay only as before`() async throws {
            let device = try await outdatedCall()
            device.accounts.services = [relay(expiring: device.date + .seconds(600), password: "fresh")]

            try await device.hearJingle("transport-info", "own-1", CallXML.update("peer2"))
            #expect(device.accounts.serviceRequests == 2)
            #expect(device.media?.networks.last?.servers.map(\.password) == ["fresh"])
            #expect(device.media?.networks.map(\.allowsDirectConnection) == [false, false])
            #expect(device.media?.peerUfrags == ["peer2"])
            #expect(device.sent == ["result"])

            try await device.hearJingle("transport-info", "own-1", CallXML.update("peer3"))
            #expect(device.accounts.serviceRequests == 2)
            #expect(device.media?.peerUfrags == ["peer3"])
        }

        enum Answer: CaseIterable {
            case error, silence, noRelay
        }

        @Test(arguments: Answer.allCases)
        func `the peer gets its new path with the old credentials when the server has no others`(answer: Answer) async throws {
            let device = try await outdatedCall()
            switch answer {
            case .error: device.accounts.services = nil
            case .silence: device.accounts.servicesHang = true
            case .noRelay: device.accounts.services = []
            }

            try await device.hearJingle("transport-info", "own-1", CallXML.update("peer2"))
            await device.pass(.seconds(5))

            #expect(device.accounts.serviceRequests == 2)
            #expect(Set(device.media?.networks ?? []).count == 1)
            #expect(device.media?.peerUfrags == ["peer2"])
            #expect(device.sent == ["result"])
        }

        @Test
        func `a call that ends while the server is asked for the peer's new path leaves its media alone`() async throws {
            let device = try await outdatedCall()
            let hold = AsyncSemaphore()
            device.accounts.servicesHold = hold
            try await device.hearJingle("transport-info", "own-1", CallXML.update("peer2"))
            try #require(device.accounts.serviceRequests == 2)

            try device.service.hangUp(#require(device.current?.id))
            await hold.signal()
            await device.settle()

            #expect(device.media?.brokenRules == [])
            #expect(device.media?.networks.count == 1)
            #expect(device.media?.calls.last == .applyOffer)
        }

        @Test(arguments: [CallStep.ring, .place], [nil, CallConnectionState.failed])
        func `an accepted session whose media never flows ends as lost`(call: CallStep, state: CallConnectionState?) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await call.run(device)
            let callID = try #require(device.current?.callID)
            if device.current?.direction == .incoming {
                try await device.acceptCurrent()
                try await device.hearJingle("session-initiate", callID, CallXML.bundle + CallXML.audio())
            } else {
                await device.hear(.proceed, callID)
                try await device.hearJingle("session-accept", callID, CallXML.bundle + CallXML.audio(setup: "active"))
            }
            device.clearSent()

            if let state { await device.path(is: state) }
            await device.pass(.seconds(29))
            #expect(device.phase == .connecting)
            await device.pass(.seconds(1))

            #expect(device.sent == ["session-terminate connectivity-error", "finish connectivity-error"])
            #expect(device.row(callID)?.ending == CallEnding(outcome: .failed, problem: .connectionLost, length: nil))
            #expect(device.hasClosedItsMedia)
        }
    }

    // MARK: - The Chat Connection

    @MainActor
    struct Signalling {
        @Test
        func `a dropped connection leaves a call alone whose media flows`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)

            await device.drop()
            await device.pass(.seconds(100))
            await device.resume()

            #expect(device.phase == .live)
            #expect(device.current?.isDetached == false)
            #expect(device.sent == ["ping"])
        }

        @Test
        func `a path that broke during the outage is replaced once the stream resumes`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)
            await device.drop()
            await device.path(is: .failed)
            await device.pass(.seconds(20))
            #expect(device.sent.isEmpty)

            await device.resume()

            #expect(device.sent.contains("transport-info"))
        }

        @Test(arguments: [true, false])
        func `a call survives a new session without its signalling, until its media path breaks`(hadStreamManagement: Bool) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)
            await device.drop()
            if hadStreamManagement { await device.pass(.seconds(5)) }
            try await device.beginSession(as: "new")
            await device.finishCatchUp()

            #expect(device.phase == .live)
            #expect(try !device.service.canAddMedia(to: #require(device.current)))
            await device.path(is: .failed)
            await device.pass(.seconds(30))

            #expect(device.sent == ["finish connectivity-error"])
            #expect(device.row("in")?.ending?.problem == .connectionLost)
        }

        @Test
        func `hanging up works without a connection and reaches the peer later`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)
            await device.drop()

            try await CallStep.hangUp.run(device)
            #expect(device.outcome("in") == .answered)
            #expect(device.sent.isEmpty)
            await device.resume()

            #expect(device.sent.filter { $0 != "ping" } == ["session-terminate success", "finish success"])
        }

        @Test
        func `a call cannot be accepted while Ducko reconnects, and can be declined`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.hear(.propose([.audio]), "in")
            let call = try #require(device.current)
            await device.drop()

            #expect(!device.service.canAccept(call))
            await #expect(throws: CallError.reconnecting) { try await device.service.accept(call.id) }
            #expect(device.phase == .ringingHere)
            try device.service.decline(call.id)
            try await device.beginSession(as: "new")

            #expect(device.sent == ["ringing", "reject decline"])
        }

        @Test
        func `a call placed here without a connection for its whole minute is lost`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()
            await device.drop()

            await device.pass(.seconds(60))

            #expect(device.row("own-1")?.ending == CallEnding(outcome: .failed, problem: .connectionLost, length: nil))
        }

        @Test
        func `a call placed before a new session is answered after it`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()
            await device.drop()
            try await device.beginSession(as: "new")

            await device.hear(.proceed, "own-1")

            #expect(device.sent == ["propose", "session-initiate"])
        }

        @Test
        func `an answer read from the archive starts the session`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()
            await device.drop()
            await device.pass(.seconds(10))
            try await device.beginSession(as: "new")

            await device.finishCatchUp(with: [
                device.archived(.propose([.audio]), "own-1", from: "alice@example.com/mac", to: "bob@example.com", age: .seconds(10)),
                device.archived(.proceed, "own-1", from: "bob@example.com/phone", to: "alice@example.com/mac", age: .seconds(5))
            ])

            #expect(device.sent == ["propose", "session-initiate"])
            #expect(device.sentStanzas.last?.attribute("to") == "bob@example.com/phone")
        }
    }

    // MARK: - Verdicts

    @MainActor
    struct Verdicts {
        @Test(arguments: [CallStep.ring, .quiet])
        func `a call whose time passed offline is missed once a resumed stream has told everything`(state: CallStep) async throws {
            let device = try CallDevice("alice@example.com/mac", contacts: ["bob@example.com", "carol@example.com"])
            try await state.run(device)
            await device.drop()
            await device.pass(.seconds(70))
            #expect(device.current == nil)

            await device.resume()
            #expect(device.outcome("in") == nil)
            try await device.answerPing()

            #expect(device.outcome("in") == .missed)
        }

        @Test
        func `an answer from the phone that the server held back counts before the verdict`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.hear(.propose([.audio]), "in")
            await device.drop()
            await device.pass(.seconds(70))
            await device.resume()

            await device.overhear(.proceed, "in")
            try await device.answerPing()

            #expect(device.outcome("in") == .answeredElsewhere)
        }

        /// The client reads what the server had kept before it tells that the stream resumed.
        @Test(arguments: [false, true])
        func `an answer among what the server had kept counts before the stream tells that it resumed`(isCarbon: Bool) async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.drop()
            await device.pass(.seconds(90))

            await device.resume {
                if isCarbon {
                    // The caller named the phone, so its proposal comes as a copy as well.
                    let proposal = device.archived(.propose([.audio]), "in", from: "bob@example.com/phone", to: "alice@example.com/phone", age: .seconds(80))
                    device.receiveCarbon(of: proposal.forwarded.message.element, isOwn: false, sentAt: proposal.forwarded.sentTime)
                } else {
                    await device.hear(.propose([.audio]), "in", delayedBy: .seconds(80))
                }
                await device.overhear(.proceed, "in")
            }
            try await device.answerPing()

            #expect(device.outcome("in") == .answeredElsewhere)
            #expect(device.sent == ["ping"])
        }

        @Test
        func `no verdict falls while a slow catch-up runs`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.hear(.propose([.audio]), "in")
            await device.drop()
            try await device.beginSession(as: "new")
            await device.pass(.seconds(100))
            #expect(device.outcome("in") == nil)

            await device.finishCatchUp(with: [
                device.archived(.proceed, "in", from: "alice@example.com/phone", to: "bob@example.com/phone", age: .seconds(90))
            ])

            #expect(device.outcome("in") == .answeredElsewhere)
        }

        @Test
        func `on a server without an archive the lack of an answer counts at once`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.hear(.propose([.audio]), "in")
            await device.drop()
            await device.pass(.seconds(70))
            try await device.beginSession(as: "new")

            await device.finishCatchUp(coverage: .noArchive)

            #expect(device.outcome("in") == .missed)
        }

        @Test
        func `an archive that was not read to its end leaves the outcome open`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.hear(.propose([.audio]), "in")
            await device.drop()
            await device.pass(.seconds(70))
            try await device.beginSession(as: "new")

            await device.finishCatchUp(coverage: .incomplete)

            #expect(device.service.calls.isEmpty)
            #expect(device.row("in")?.ending == nil)
        }

        @Test
        func `a host without an engine asks nothing after a resume and leaves the outcome open`() async throws {
            let device = try CallDevice("alice@example.com/cli", hasEngine: false)
            await device.hear(.propose([.audio]), "in")
            await device.drop()
            await device.pass(.seconds(70))

            await device.resume()

            #expect(device.sent.isEmpty)
            #expect(device.service.calls.isEmpty)
            #expect(device.row("in")?.ending == nil)
        }

        /// It cannot tell when the server has delivered everything.
        @Test(arguments: [false, true])
        func `a host without an engine leaves an old call open that a resumed stream had kept`(isCarbon: Bool) async throws {
            let device = try CallDevice("alice@example.com/cli", hasEngine: false)
            await device.drop()
            await device.pass(.seconds(90))

            await device.resume {
                if isCarbon {
                    let proposal = device.archived(.propose([.audio]), "in", from: "bob@example.com/phone", to: "alice@example.com/phone", age: .seconds(80))
                    device.receiveCarbon(of: proposal.forwarded.message.element, isOwn: false, sentAt: proposal.forwarded.sentTime)
                } else {
                    await device.hear(.propose([.audio]), "in", delayedBy: .seconds(80))
                }
                await device.settle()
                #expect(device.rows.isEmpty)
            }
            await device.overhear(.proceed, "in")

            let row = try #require(device.row("in"))
            #expect(row.ending == nil)
            #expect(device.service.calls.isEmpty)
        }

        @Test
        func `an answer on its way at the end of the minute still counts`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.hear(.propose([.audio]), "in")
            await device.pass(.seconds(63))
            #expect(device.outcome("in") == nil)

            await device.overhear(.proceed, "in")

            #expect(device.outcome("in") == .answeredElsewhere)
        }

        @Test
        func `a call whose time passed offline does not keep the next caller busy`() async throws {
            let device = try CallDevice("alice@example.com/mac", contacts: ["bob@example.com", "carol@example.com"])
            await device.hear(.propose([.audio]), "in")
            await device.drop()
            await device.pass(.seconds(61))
            await device.resume()

            await device.hear(.propose([.audio]), "next", from: "carol@example.com/phone")
            try await device.answerPing()

            #expect(device.current?.callID == "next")
            #expect(!device.sent.contains("reject busy"))
        }

        struct KeptProposal {
            let age: Duration
            let phase: Call.Phase?
            let outcome: CallOutcome?
        }

        @Test(arguments: [
            KeptProposal(age: .seconds(20), phase: .ringingHere, outcome: nil),
            KeptProposal(age: .seconds(90), phase: nil, outcome: .missed)
        ])
        func `a proposal the server kept counts by its age once nothing more can come`(proposal: KeptProposal) async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.drop()
            await device.resume()

            await device.hear(.propose([.audio]), "in", delayedBy: proposal.age)
            #expect(device.rows.isEmpty)
            try await device.answerPing()

            #expect(device.phase == proposal.phase)
            #expect(device.outcome("in") == proposal.outcome)
        }
    }

    // MARK: - The Archive

    /// Only what a call does because of what the archive holds. Its record is another matter.
    @MainActor
    struct Archive {
        private let bob = "bob@example.com/phone"

        @Test
        func `a call the archive still holds open rings`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")

            await device.finishCatchUp(with: [device.archived(.propose([.audio]), "in", from: bob, to: "alice@example.com", age: .seconds(20))])

            #expect(device.phase == .ringingHere)
            await device.pass(.seconds(40))
            #expect(device.current == nil)
        }

        @Test
        func `a call that is over in the archive neither rings nor ties with the user's own`() async throws {
            let device = try CallDevice("alice@example.com/mac", callID: { _ in "b" })
            try await device.beginSession(as: "new")
            try await device.call()

            await device.finishCatchUp(with: [
                device.archived(.propose([.audio]), "a", from: bob, to: "alice@example.com", age: .seconds(20)),
                device.archived(.reject(CallEndReason(.decline)), "a", from: "alice@example.com/phone", to: bob, age: .seconds(10))
            ])

            #expect(device.sent == ["propose"])
            #expect(device.outcome("a") == .declinedElsewhere)
            #expect(device.phase == .proposing)
        }

        @Test
        func `an ending that came live during the read keeps the call from ringing`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")
            await device.hear(.retract(CallEndReason(.cancel)), "in")

            await device.finishCatchUp(with: [device.archived(.propose([.audio]), "in", from: bob, to: "alice@example.com", age: .seconds(20))])

            #expect(device.sent.isEmpty)
            #expect(device.outcome("in") == .missed)
        }

        @Test
        func `nothing rings after an incomplete read`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")

            await device.finishCatchUp(
                with: [device.archived(.propose([.audio]), "in", from: bob, to: "alice@example.com", age: .seconds(20))], coverage: .incomplete
            )
            await device.pass(.seconds(100))

            #expect(device.sent.isEmpty)
            #expect(device.service.calls.isEmpty)
            #expect(device.row("in") != nil)
            #expect(device.outcome("in") == nil)
        }

        @Test
        func `what was held back while a catch-up was cut short waits for the next one`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")
            await device.hear(.propose([.audio]), "in", delayedBy: .seconds(300))
            await device.overhear(.proceed, "other")
            await device.drop()
            await device.resume()
            try await device.answerPing()
            #expect(device.row("in") != nil)
            #expect(device.outcome("in") == nil)
            #expect(device.row("other") == nil)

            await device.drop()
            try await device.beginSession(as: "newer")
            await device.finishCatchUp(with: ["in", "other"].flatMap { callID in
                [
                    device.archived(.propose([.audio]), callID, from: bob, to: "alice@example.com", age: .seconds(300)),
                    device.archived(.proceed, callID, from: "alice@example.com/phone", to: bob, age: .seconds(290))
                ]
            })

            #expect(device.outcome("in") == .answeredElsewhere)
            #expect(device.outcome("other") == .answeredElsewhere)
        }

        @Test
        func `an answer whose proposal nobody has read counts once the archive has it`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.overhear(.proceed, "in")
            await device.drop()
            try await device.beginSession(as: "new")

            await device.finishCatchUp(with: [device.archived(.propose([.audio]), "in", from: bob, to: "alice@example.com", age: .seconds(20))])

            #expect(device.outcome("in") == .answeredElsewhere)
            #expect(device.sent.isEmpty)
        }

        @Test(arguments: [false, true])
        func `a call from an incomplete read rings once a complete one shows that nobody answered`(isAnswered: Bool) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")
            let proposal = device.archived(.propose([.audio]), "in", from: bob, to: "alice@example.com", age: .seconds(10))
            await device.finishCatchUp(with: [proposal], coverage: .incomplete)
            #expect(device.service.calls.map(\.phase) == [.quiet])
            await device.drop()
            await device.pass(.seconds(10))
            try await device.beginSession(as: "newer")

            let answer = device.archived(.proceed, "in", from: "alice@example.com/phone", to: bob, age: .seconds(5))
            await device.finishCatchUp(with: [proposal] + (isAnswered ? [answer] : []))

            #expect(device.sent == (isAnswered ? [] : ["ringing"]))
            #expect(device.phase == (isAnswered ? nil : .ringingHere))
        }

        @Test
        func `a call that was not to ring stays quiet after a new session`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.quiet.run(device)
            device.accounts.isDoNotDisturb = false
            await device.drop()
            try await device.beginSession(as: "new")

            await device.finishCatchUp(with: [device.archived(.propose([.audio]), "in", from: bob, to: "alice@example.com", age: .zero)])

            #expect(device.sent.isEmpty)
            #expect(device.service.calls.map(\.phase) == [.quiet])
        }

        struct Telling: CustomTestStringConvertible {
            let testDescription: String
            /// Has the call `again` told, sent some seconds ago where the message says when.
            let run: @MainActor @Sendable (CallDevice, Duration) async throws -> Void
        }

        nonisolated static let kept = [
            Telling(testDescription: "the archive tells of it") { device, age in
                await device.drop()
                try await device.beginSession(as: "new")
                await device.finishCatchUp(with: [
                    device.archived(.propose([.audio]), "again", from: "bob@example.com/phone", to: "alice@example.com", age: age)
                ])
            },
            Telling(testDescription: "the server had kept it") { device, age in
                await device.drop()
                await device.resume()
                await device.hear(.propose([.audio]), "again", delayedBy: age)
                try await device.answerPing()
            }
        ]
        nonisolated static let unstamped = [
            Telling(testDescription: "the server had kept it and does not say so") { device, _ in
                await device.drop()
                await device.resume { await device.hear(.propose([.audio]), "again") }
                try await device.answerPing()
            },
            Telling(testDescription: "it comes while the archive of a new session is read") { device, _ in
                await device.drop()
                try await device.beginSession(as: "new")
                await device.hear(.propose([.audio]), "again")
                await device.finishCatchUp()
            }
        ]

        @Test(arguments: kept, [CallStep.run, .ring])
        func `an earlier call of the same person leaves a later one alone and is missed`(telling: Telling, state: CallStep) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await state.run(device)
            let phase = device.phase
            device.clearSent()

            try await telling.run(device, .seconds(20))

            #expect(device.service.calls.map(\.callID) == ["in"])
            #expect(device.phase == phase)
            #expect(device.outcome("again") == .missed)
            #expect(device.row("again")?.hasRung == false)
            #expect(!device.sent.contains { $0 != "ping" })
        }

        @Test(arguments: kept + unstamped, [(CallStep.run, CallOutcome.answered), (.ring, .missed)])
        func `whoever calls back around a reconnect ends their earlier call and rings`(
            telling: Telling, earlier: (state: CallStep, outcome: CallOutcome)
        ) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await earlier.state.run(device)
            await device.pass(.seconds(30))

            try await telling.run(device, .seconds(10))

            #expect(device.phase == .ringingHere)
            #expect(device.current?.callID == "again")
            #expect(device.sent.last == "ringing")
            // Nothing tells how the earlier one ended, so its time has to pass.
            await device.pass(.seconds(35))
            #expect(device.outcome("in") == earlier.outcome)
            #expect(device.service.calls.map(\.callID) == ["again"])
        }

        @Test(arguments: [CallService.ArchiveCoverage.complete, .noArchive])
        func `an earlier call that nobody answered is missed, and does not ring again once the later one is over`(
            coverage: CallService.ArchiveCoverage
        ) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.ring.run(device)
            await device.drop()
            try await device.beginSession(as: "new")
            await device.pass(.seconds(20))
            await device.hear(.propose([.audio]), "again")
            await device.hear(.retract(CallEndReason(.cancel)), "again")
            device.clearSent()

            let first = device.archived(.propose([.audio]), "in", from: "bob@example.com/phone", to: "alice@example.com", age: .seconds(20))
            await device.finishCatchUp(with: coverage == .complete ? [first] : [], coverage: coverage)
            #expect(device.service.calls.map(\.phase) == [.undecided])
            await device.pass(.seconds(45))

            #expect(device.outcome("in") == .missed)
            #expect(device.row("in")?.hasRung == true)
            #expect(device.sent.isEmpty)
        }

        @Test(arguments: [CallStep.quiet, .ring])
        func `an earlier call the phone answered during the gap is not missed when the caller calls again`(earlier: CallStep) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await earlier.run(device)
            await device.drop()
            try await device.beginSession(as: "new")
            await device.pass(.seconds(20))

            await device.hear(.propose([.audio]), "again")
            #expect(device.service.calls.map(\.phase) == [.undecided, device.accounts.isDoNotDisturb ? .quiet : .ringingHere])
            #expect(device.outcome("in") == nil)
            await device.finishCatchUp(with: [
                device.archived(.propose([.audio]), "in", from: "bob@example.com/phone", to: "alice@example.com", age: .seconds(20)),
                device.archived(.proceed, "in", from: "alice@example.com/phone", to: "bob@example.com/phone", age: .seconds(10))
            ])

            #expect(device.outcome("in") == .answeredElsewhere)
            #expect(device.service.calls.map(\.callID) == ["again"])
        }

        @Test(arguments: [CallService.ArchiveCoverage.complete, .incomplete])
        func `an archive read to its end settles nothing while a resumed stream can tell more`(coverage: CallService.ArchiveCoverage) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")
            await device.drop()

            await device.resume { await device.hear(.propose([.audio]), "kept") }
            await device.finishCatchUp(
                with: [device.archived(.propose([.audio]), "read", from: bob, to: "alice@example.com", age: .seconds(80))], coverage: coverage
            )
            await device.overhear(.proceed, "read")
            await device.overhear(.proceed, "kept")
            try await device.answerPing()

            #expect(device.outcome("read") == .answeredElsewhere)
            #expect(device.outcome("kept") == .answeredElsewhere)
            #expect(device.sent == ["ping"])
        }

        @Test(arguments: [CallStep("no other call") { _ in }, .run])
        func `a proposal that a resumed stream repeats waits for the answer behind it`(state: CallStep) async throws {
            let device = try CallDevice("alice@example.com/mac", contacts: ["bob@example.com", "carol@example.com"])
            try await state.run(device)
            await device.drop()

            await device.resume { await device.hear(.propose([.audio]), "kept", from: "carol@example.com/phone") }
            await device.overhear(.proceed, "kept", to: "carol@example.com/phone")
            #expect(device.row("kept") == nil)
            try await device.answerPing()

            #expect(device.outcome("kept") == .answeredElsewhere)
            #expect(device.sent == ["ping"])
        }

        /// An answer the server had kept as well is only in the archive. One to a call of this moment comes over the stream.
        @Test(arguments: [(nil, .ringingHere), (.seconds(10), .quiet)] as [(Duration?, Call.Phase)])
        func `after a catch-up that was cut short only a call of this moment rings`(delay: Duration?, phase: Call.Phase) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")
            await device.drop()

            await device.resume { await device.hear(.propose([.audio]), "in", delayedBy: delay) }
            try await device.answerPing()

            #expect(device.service.calls.map(\.phase) == [phase])
        }

        @Test
        func `a proposal held back in a session that is over does not ring after an incomplete read`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.drop()
            await device.resume { await device.hear(.propose([.audio]), "in") }
            await device.drop()
            try await device.beginSession(as: "new")

            await device.finishCatchUp(coverage: .incomplete)

            #expect(device.service.calls.map(\.phase) == [.quiet])
            #expect(!device.sent.contains("ringing"))
        }

        @Test
        func `whoever sends the most loses their oldest messages when too many are held back`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.beginSession(as: "new")
            await device.hear(.propose([.audio]), "carol", from: "carol@example.com/phone", delayedBy: .seconds(1))

            for index in 0 ... CallService.memoryLimit {
                let ending = device.archived(.retract(CallEndReason(.cancel)), "call-\(index)", from: bob, to: "alice@example.com", age: .zero)
                device.service.receiveCallEvent(.messageReceived(ending.forwarded.message), accountID: device.accountID)
            }

            let held = try #require(device.service.openQuestions[device.accountID]?.heldMessages.map(\.message.id))
            #expect(held.count == CallService.memoryLimit)
            #expect(held.prefix(2) == ["carol", "call-2"])
            #expect(held.last == "call-\(CallService.memoryLimit)")
        }

        @Test
        func `this device's own answer read back does not end the call it is in`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)
            await device.drop()
            try await device.beginSession(as: "new")

            await device.finishCatchUp(with: [
                device.archived(.propose([.audio]), "in", from: bob, to: "alice@example.com", age: .seconds(20)),
                device.archived(.proceed, "in", from: "alice@example.com/mac", to: bob, age: .seconds(10))
            ])

            #expect(device.phase == .live)
            #expect(device.rows.count == 1)
        }
    }

    // MARK: - What Views Show

    @MainActor
    struct Shown {
        @Test
        func `muting and audio trouble show in the call`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)

            device.service.setMuted(true)
            device.media?.emit(.speakingWhileMuted(true))
            device.media?.emit(.audioRunning(false))
            await device.settle()
            #expect(device.media?.isMuted == true)
            #expect(device.current?.isSpeakingWhileMuted == true)
            #expect(device.current?.hasAudioTrouble == true)

            device.service.setMuted(false)
            #expect(device.current?.isSpeakingWhileMuted == false)
        }

        @Test
        func `a call blocks the call button of every other chat`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            #expect(!device.service.isOnCall(besides: "carol@example.com", accountID: device.accountID))
            try await device.call()

            #expect(device.service.isOnCall(besides: "carol@example.com", accountID: device.accountID))
            #expect(device.service.isOnCall(besides: "bob@example.com", accountID: UUID()))
            #expect(!device.service.isOnCall(besides: "bob@example.com", accountID: device.accountID))
        }

        @Test
        func `a call placed here shows that the peer's device rings`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()

            await device.hear(.ringing, "own-1")

            #expect(device.phase == .peerRinging)
        }
    }
}
