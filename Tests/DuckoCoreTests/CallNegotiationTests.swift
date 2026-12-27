import DuckoTestSupport
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let offerCall = ScriptedCallMedia.Call.makeOffer(restartingICE: false)
private let restartCall = ScriptedCallMedia.Call.makeOffer(restartingICE: true)

@MainActor
private func expectNoTrouble(_ sides: CallSide..., sourceLocation: SourceLocation = #_sourceLocation) {
    for side in sides {
        #expect(side.media.brokenRules.isEmpty, sourceLocation: sourceLocation)
        #expect(side.failures.isEmpty, sourceLocation: sourceLocation)
    }
}

enum CallNegotiationTests {
    @MainActor
    struct OfferAndAnswer {
        @Test
        func `Both sides' candidates reach the other engine once it knows whom they are for`() async throws {
            let (caller, callee) = try await CallSide.connected()

            caller.find("caller1")
            callee.find("callee1")

            try await eventually { callee.media.candidates == ["caller1"] && caller.media.candidates == ["callee1"] }
            expectNoTrouble(caller, callee)
        }

        @Test
        func `Candidates that come before the peer's answer wait for it, and only those that fit it are used`() async throws {
            let side = try CallSide("side")
            let callee = try await ScriptedCaller.called(by: side)
            try callee.send("transport-info", CallXML.update("other", candidates: 1))
            try callee.send("transport-info", CallXML.update("peer1", candidates: 2))
            try await eventually { side.sent.count { $0 == "result" } == 2 }
            #expect(side.media.candidates.isEmpty)

            try callee.send("session-accept", CallXML.bundle + CallXML.audio(setup: "active"))

            try await eventually { side.media.candidates == ["peer1", "peer1"] }
            expectNoTrouble(side)
        }

        @Test
        func `A peer that does not answer can only leave a limited number of candidates waiting`() async throws {
            let side = try CallSide("side")
            let callee = try await ScriptedCaller.called(by: side)
            for _ in 0 ..< 3 {
                try callee.send("transport-info", CallXML.update("peer1", candidates: 100))
            }
            try callee.send("session-accept", CallXML.bundle + CallXML.audio(setup: "active"))
            try callee.send("transport-info", CallXML.update("peer1", candidates: 1))

            try await eventually { side.sent.count { $0 == "result" } == 5 }

            #expect(side.media.candidates.count == 201)
        }

        @Test
        func `Of several videos in an offer only the first is used, and the answer keeps them all`() async throws {
            let side = try CallSide("side")
            _ = try await ScriptedCaller.calling(side, contents: CallXML.audio() + CallXML.video() + CallXML.video(name: "2"))

            let offer = try JingleCallDescription(offer: #require(side.media.applied.first), author: .initiator)

            #expect(offer.contents.map(\.name) == ["0", "1", "2"])
            #expect(offer.contents.map(\.senders) == [.both, .both, .none])
            expectNoTrouble(side)
        }

        @Test
        func `An accept that names other contents than the offer ends the call`() async throws {
            let side = try CallSide("side")
            let callee = try await ScriptedCaller.called(by: side)

            try callee.send("session-accept", CallXML.audio(setup: "active") + CallXML.video())

            try await eventually { side.failures.map(\.condition) == [.failedApplication] }
        }

        @Test(arguments: [offerCall, .applyAnswer])
        func `An engine that fails ends the call with one reason`(call: ScriptedCallMedia.Call) async throws {
            let side = try CallSide("side")
            side.media.refuse(call)
            if call == offerCall {
                try side.place(to: #require(FullJID.parse("peer@example.com/phone")))
            } else {
                let callee = try await ScriptedCaller.called(by: side)
                try callee.send("session-accept", CallXML.audio(setup: "active"))
            }

            try await eventually { side.failures.map(\.condition) == [.mediaError] }
            side.negotiation?.restartICE()
            await leaveTimeForUnwantedWork()
            #expect(side.media.calls.last == call)
        }

        @Test
        func `Ending the call while the engine works sends nothing and leaves the engine alone`() async throws {
            let side = try CallSide("side")
            let hold = side.media.holdNextCall()
            try side.place(to: #require(FullJID.parse("peer@example.com/phone")))
            side.negotiation?.restartICE()
            try await eventually { side.media.calls == [offerCall] }

            side.negotiation?.close()
            await hold.signal()

            await leaveTimeForUnwantedWork()
            #expect(side.sent.isEmpty)
            #expect(side.media.calls == [offerCall])
            #expect(side.failures.isEmpty)
        }
    }

    @MainActor
    struct Restarts {
        @Test(arguments: [JingleParty.initiator, .responder])
        func `A restart by either side ends with new credentials on both, and each keeps its DTLS role`(party: JingleParty) async throws {
            let (caller, callee) = try await CallSide.connected()
            let (own, other) = party == .initiator ? (caller, callee) : (callee, caller)

            own.negotiation?.restartICE()
            try await eventually { own.sent.count == 1 && other.sent == ["result"] }
            other.find(other === caller ? "caller2" : "callee2")
            try await eventually { own.media.applied.count == 2 }

            #expect(caller.media.peerUfrags == ["callee2"])
            #expect(callee.media.peerUfrags == ["caller2"])
            #expect(try #require(other.media.applied.last).contains("a=setup:actpass"))
            #expect(try #require(own.media.applied.last).contains(own === caller ? "a=setup:active" : "a=setup:passive"))
            expectNoTrouble(caller, callee)
        }

        /// The exchange as Conversations has it, with the peer's candidate following its result.
        @Test
        func `Own new candidates wait for the peer's result, and those for the old path do not`() async throws {
            let side = try CallSide("side")
            let caller = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.negotiation?.restartICE()
            side.find("side2")
            side.find("side1")
            try await eventually { side.sent.last == "candidate side1" }
            #expect(side.sent.suffix(2) == ["restart side2", "candidate side1"])

            try caller.answer(side.requestID(of: "restart side2"))
            try caller.send("transport-info", CallXML.update("peer2", candidates: 1))

            try await eventually { side.media.candidates == ["peer2"] }
            #expect(side.sent.suffix(2).sorted() == ["candidate side2", "result"])
            #expect(side.media.isStable)
            expectNoTrouble(side)
        }

        @Test(arguments: [0, 2])
        func `The peer's restart is acknowledged before the candidates that answer it`(candidateCount: Int) async throws {
            let side = try CallSide("side")
            let caller = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            let before = side.sent.count

            try caller.send("transport-info", CallXML.update("peer2", candidates: candidateCount))
            try await eventually { side.media.peerUfrags == ["peer2"] }
            side.find("side2")

            try await eventually { side.sent.count == before + 2 }
            #expect(side.sent.suffix(2) == ["result", "candidate side2"])
            #expect(side.media.candidates == Array(repeating: "peer2", count: candidateCount))
            expectNoTrouble(side)
        }

        @Test
        func `Candidates for replaced credentials are dropped on both sides`() async throws {
            let side = try CallSide("side")
            let caller = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            try caller.send("transport-info", CallXML.update("peer2"))
            let before = side.sent.count + 1

            try caller.send("transport-info", CallXML.update("peer1", candidates: 1))
            try caller.send("transport-info", CallXML.update("peer2", candidates: 1))
            try await eventually { side.sent.count == before + 2 }
            side.find("side1")
            side.find("side2")

            try await eventually { side.sent.last == "candidate side2" }
            #expect(side.sent.suffix(from: before) == ["result", "result", "candidate side2"])
            #expect(side.media.candidates == ["peer2"])
            #expect(side.media.applied.count == 2)
            expectNoTrouble(side)
        }

        @Test
        func `An own restart waits until the peer has seen the answer to its own`() async throws {
            let (caller, callee) = try await CallSide.connected()
            caller.negotiation?.restartICE()
            try await eventually { callee.sent == ["result"] }

            callee.negotiation?.restartICE()
            callee.find("callee2")
            try await eventually { callee.sent.last == "candidate callee2" }
            #expect(callee.sent == ["result", "candidate callee2"])

            callee.negotiation?.restartICE()
            try await eventually { callee.sent.last == "restart callee3" }
            expectNoTrouble(caller, callee)
        }

        @Test
        func `Without a bundle nobody restarts, and candidates still count`() async throws {
            let side = try CallSide("side")
            let caller = try await ScriptedCaller.calling(side, contents: CallXML.audio())
            let before = side.sent.count

            side.negotiation?.restartICE()
            try caller.send("transport-info", CallXML.update("peer2"))
            try caller.send("transport-info", CallXML.update("peer1", candidates: 1))

            try await eventually { side.sent.count == before + 2 }
            #expect(side.sent.suffix(2) == ["feature-not-implemented", "result"])
            #expect(side.media.calls == [.applyOffer, .makeAnswer])
            #expect(side.media.candidates == ["peer1"])
        }

        @Test
        func `A request for a content the call does not have is refused`() async throws {
            let side = try CallSide("side")
            let caller = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())

            try caller.send("transport-info", CallXML.update("peer2", candidates: 1, name: "7"))

            try await eventually { side.sent.last == "item-not-found" }
            #expect(side.media.applied.count == 1)
        }
    }

    @MainActor
    struct Collisions {
        /// Each side's request leaves before it knows of the other's. The refusal of the responder's arrives after it took
        /// the initiator's.
        @Test
        func `When both sides restart at once, the initiator's restart wins`() async throws {
            let (caller, callee) = try await CallSide.connected()
            caller.isHeld = true
            callee.isHeld = true
            caller.negotiation?.restartICE()
            callee.negotiation?.restartICE()
            caller.find("caller2")
            callee.find("callee2")
            try await eventually { caller.sent == ["restart caller2"] && callee.sent == ["restart callee2"] }

            caller.isHeld = false
            callee.isHeld = false
            try await eventually { callee.media.candidates == ["caller2"] && caller.sent.contains("tie-break") }
            callee.find("callee3")

            try await eventually { caller.sent == ["restart caller2", "tie-break", "candidate caller2", "result"] }
            try await eventually { callee.sent == ["restart callee2", "result", "result", "candidate callee3"] }
            try await eventually { caller.media.candidates == ["callee3"] }
            #expect(callee.media.candidates == ["caller2"])
            #expect(caller.media.peerUfrags == ["callee3"])
            #expect(callee.media.peerUfrags == ["caller2"])
            #expect(callee.media.calls.suffix(4) == [restartCall, .rollBack, .applyOffer, .makeAnswer])
            expectNoTrouble(caller, callee)
        }

        @Test
        func `A restart of the peer that arrives while the engine prepares an own one is handled after it`() async throws {
            let side = try CallSide("side")
            let caller = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            let before = side.sent.count
            let hold = side.media.holdNextCall()
            side.negotiation?.restartICE()
            try await eventually { side.media.calls.last == restartCall }

            try caller.send("transport-info", CallXML.update("peer2"))
            await hold.signal()

            try await eventually { side.sent.count == before + 2 }
            #expect(side.sent.suffix(2) == ["restart side2", "result"])
            #expect(side.media.peerUfrags == ["peer2"])
            expectNoTrouble(side)
        }

        enum Failure: CaseIterable {
            case tieBreak, otherError, noReply, noCredentials
        }

        @Test(arguments: Failure.allCases)
        func `An own restart the peer does not complete is taken back, and a later one works`(failure: Failure) async throws {
            let side = try CallSide("side")
            let callee = try await ScriptedCaller.called(by: side)
            try callee.send("session-accept", CallXML.bundle + CallXML.audio(setup: "active"))
            try await eventually { side.media.applied.count == 1 }
            side.negotiation?.restartICE()
            side.find("side2")
            try await eventually { side.sent.last == "restart side2" }

            switch failure {
            case .tieBreak: try callee.answer(side.requestID(of: "restart side2"), error: "<error type='cancel'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/><tie-break xmlns='urn:xmpp:jingle:errors:1'/></error>")
            case .otherError: try callee.answer(side.requestID(of: "restart side2"), error: "<error type='cancel'><bad-request xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>")
            case .noReply: break
            case .noCredentials: try callee.answer(side.requestID(of: "restart side2"))
            }
            if failure == .noReply || failure == .noCredentials {
                try await eventually { side.clock.pendingCount == 1 }
                side.clock.advance(by: .seconds(31))
            }
            try await eventually { side.media.calls.last == .rollBack && side.media.isStable }
            #expect(side.sent.contains("candidate side2") == (failure == .noCredentials))

            side.negotiation?.restartICE()
            try await eventually { side.sent.last == "restart side3" }
            try callee.answer(side.requestID(of: "restart side3"))
            try callee.send("transport-info", CallXML.update("peer3", candidates: 1))
            try await eventually { side.media.candidates == ["peer3"] }
            expectNoTrouble(side)
        }

        /// Answering it as if it were a restart would have both sides answer each other without end.
        @Test
        func `The answer to a restart that was given up is not taken for a restart`() async throws {
            let side = try CallSide("side")
            let caller = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.negotiation?.restartICE()
            try await eventually { side.sent.last == "restart side2" }
            try caller.answer(side.requestID(of: "restart side2"))
            try await eventually { side.clock.pendingCount == 1 }
            side.clock.advance(by: .seconds(31))
            try await eventually { side.media.calls.last == .rollBack }
            let before = side.sent.count

            try caller.send("transport-info", CallXML.update("peer2", candidates: 1))
            try caller.send("transport-info", CallXML.update("peer2", candidates: 1))
            try caller.send("transport-info", CallXML.update("peer3"))

            try await eventually { side.media.peerUfrags == ["peer3"] }
            try await eventually { side.sent.count == before + 3 }
            #expect(side.sent.suffix(3) == ["result", "result", "result"])
            #expect(side.media.candidates.isEmpty)
            expectNoTrouble(side)
        }
    }
}
