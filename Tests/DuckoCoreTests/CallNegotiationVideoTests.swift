import DuckoTestSupport
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

@MainActor
private func expectNoTrouble(_ sides: CallSide..., sourceLocation: SourceLocation = #_sourceLocation) {
    for side in sides {
        #expect(side.media.brokenRules.isEmpty, sourceLocation: sourceLocation)
        #expect(side.failures.isEmpty, sourceLocation: sourceLocation)
    }
}

private extension CallSide {
    /// Whether the peer gets the picture of the camera that is on.
    var isShowing: Bool {
        media.shownCamera != nil && media.shownCamera === camera?.picture && camera?.isClosed == false && isCameraShown
    }
}

private extension ScriptedCaller {
    /// Takes the video `side` added.
    func acceptVideo(_ name: String = "1", creator: String = "responder", senders: String? = nil, ufrag: String = "peer1") throws {
        try send("content-accept", JingleXML.bundle("0", name) + CallXML.video(name: name, creator: creator, senders: senders, setup: "active", ufrag: ufrag))
    }

    /// A call that began as audio, with `side` answering, and a camera that waits for this app's answer.
    static func offeredVideo(by side: CallSide) async throws -> ScriptedCaller {
        let caller = try await calling(side, contents: CallXML.bundle + CallXML.audio())
        side.turnCameraOn()
        try await eventually { side.sent.last == "content-add 1" }
        return caller
    }
}

enum CallNegotiationVideoTests {
    @MainActor
    struct Cameras {
        @Test(arguments: [JingleParty.initiator, .responder], [true, false])
        func `The first camera adds a video, and the second one joins it without another word about contents`(party: JingleParty, isBundled: Bool) async throws {
            let (caller, callee) = try await CallSide.connected(bundles: isBundled)
            let (first, second) = party == .initiator ? (caller, callee) : (callee, caller)

            first.turnCameraOn()
            try await eventually { first.isShowing && second.sent.contains("mute 1") }
            #expect(second.media.shownCamera == nil)
            second.turnCameraOn()
            try await eventually { second.isShowing && second.lastSaid == "unmute 1" }

            try await eventually { first.sent.filter { $0 != "result" } == ["content-add 1", "unmute 1"] }
            #expect(second.sent.filter { $0 != "result" } == ["content-accept 1", "mute 1", "unmute 1"])
            #expect(caller.media.videos == ["1"] && callee.media.videos == ["1"])
            expectNoTrouble(caller, callee)
        }

        @Test
        func `Two cameras at the same moment end up in the initiator's video`() async throws {
            let (caller, callee) = try await CallSide.connected()
            caller.isHeld = true
            callee.isHeld = true
            caller.turnCameraOn()
            callee.turnCameraOn()
            try await eventually { caller.sent == ["content-add 1"] && callee.sent == ["content-add 1"] }

            caller.isHeld = false
            callee.isHeld = false

            try await eventually { caller.isShowing && callee.isShowing && caller.sent.contains("tie-break") }
            #expect(callee.sent.count { $0.hasPrefix("content-add") } == 1)
            #expect(caller.media.videos == ["1"] && callee.media.videos == ["1"])
            #expect(caller.problems.isEmpty && callee.problems.isEmpty)
            expectNoTrouble(caller, callee)
        }

        @Test
        func `Turning a camera off and on again tells the peer and changes nothing else`() async throws {
            let (caller, callee) = try await CallSide.connected()
            caller.turnCameraOn()
            try await eventually { caller.isShowing && callee.sent.contains("mute 1") }
            callee.turnCameraOn()
            try await eventually { callee.isShowing }
            let descriptions = caller.media.calls.count

            callee.turnCameraOff()
            #expect(callee.media.shownCamera == nil)
            caller.turnCameraOff()
            #expect(caller.media.shownCamera == nil)
            callee.turnCameraOn()

            // What a side says is written in the background, so its last word can still be the one from before.
            try await eventually {
                callee.isShowing && callee.sent.filter { $0.hasSuffix("mute 1") } == ["mute 1", "unmute 1", "mute 1", "unmute 1"]
            }
            try await eventually { caller.sent.filter { $0.hasSuffix("mute 1") } == ["unmute 1", "mute 1"] }
            #expect(caller.media.calls.count == descriptions)
            #expect(caller.media.shownCamera == nil)
            expectNoTrouble(caller, callee)
        }

        /// Conversations asks its user first, so the answer can come long after.
        @Test
        func `A camera withdrawn while its video is unanswered never shows, and a later one does at once`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            try peer.answer(side.requestID(of: "content-add 1"))
            side.turnCameraOff()

            try peer.acceptVideo()

            try await eventually { side.sent.last == "mute 1" }
            #expect(side.sent.suffix(2) == ["result", "mute 1"])
            #expect(side.media.shownCamera == nil)
            side.turnCameraOn()
            try await eventually { side.isShowing && side.sent.last == "unmute 1" }
            #expect(side.sent.count { $0.hasPrefix("content-add") } == 1)
            expectNoTrouble(side)
        }

        @Test
        func `A camera withdrawn before the engine is done is not offered`() async throws {
            let side = try CallSide("side")
            _ = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            let hold = side.media.holdNextCall()
            side.turnCameraOn()
            try await eventually { side.media.isHeld }

            side.turnCameraOff()
            await hold.signal()

            try await eventually { side.media.calls.last == .rollBack }
            await leaveTimeForUnwantedWork()
            #expect(!side.sent.contains { $0.hasPrefix("content-add") })
            #expect(side.media.videos.isEmpty)
            expectNoTrouble(side)
        }

        @Test
        func `An engine that hangs keeps no camera on`() async throws {
            let (caller, callee) = try await CallSide.connected()
            caller.turnCameraOn()
            try await eventually { caller.isShowing }
            let hold = caller.media.holdNextCall()
            caller.negotiation?.restartICE()
            try await eventually { caller.media.isHeld }

            caller.turnCameraOff()

            #expect(caller.media.shownCamera == nil)
            try await eventually { caller.lastSaid == "mute 1" }
            await hold.signal()
            expectNoTrouble(caller, callee)
        }

        enum Loss: CaseIterable {
            case duringOffer, whileShown
        }

        @Test(arguments: Loss.allCases)
        func `Without its session a call keeps a camera the peer sees, and gives up one it has not taken`(loss: Loss) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            if loss == .whileShown {
                try peer.acceptVideo()
                try await eventually { side.isShowing }
            }

            side.negotiation?.sessionLost()

            try await eventually { side.negotiation?.isWorking == false }
            #expect(side.problems == (loss == .duringOffer ? [.signallingLost] : []))
            #expect(side.isShowing == (loss == .whileShown))
            #expect(side.media.isStable)
            expectNoTrouble(side)
        }
    }

    @MainActor
    struct Answers {
        enum Refusal: CaseIterable {
            case reject, error, silence, removal
        }

        @Test(arguments: Refusal.allCases)
        func `A video the peer does not take is withdrawn, the user is told, and another try works`(refusal: Refusal) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)

            switch refusal {
            case .reject: try peer.send("content-reject", CallXML.reference("1", creator: "responder"))
            case .error: try peer.answer(side.requestID(of: "content-add 1"), error: "<error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>")
            case .silence:
                try await eventually { side.clock.pendingCount == 1 }
                side.clock.advance(by: .seconds(31))
            case .removal: try peer.send("content-remove", CallXML.reference("1", creator: "responder"))
            }

            try await eventually { side.problems == [.notTaken] && side.media.isStable }
            #expect(side.media.videos.isEmpty)
            #expect(side.camera?.isClosed == true)
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 1" }
            try peer.acceptVideo()
            try await eventually { side.isShowing }
            expectNoTrouble(side)
        }

        @Test
        func `An offer the peer has acknowledged waits for its user without a limit`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            try peer.answer(side.requestID(of: "content-add 1"))
            try await eventually { side.clock.pendingCount == 0 }

            side.clock.advance(by: .seconds(600))
            try peer.acceptVideo()

            try await eventually { side.isShowing }
            #expect(side.problems.isEmpty)
            expectNoTrouble(side)
        }

        /// An answer without the bundle does not mean the video outside of it (XEP-0338).
        @Test(arguments: [
            CallXML.video(creator: "responder", setup: "active"), JingleXML.bundle("1") + CallXML.video(creator: "responder", setup: "active"),
            JingleXML.bundle("0", "1", "2") + CallXML.video(creator: "responder", setup: "active"),
            JingleXML.bundle("0", "2") + CallXML.video(name: "2", creator: "responder", setup: "active")
        ])
        func `An answer that does not fit the offer is refused, and the right one still counts`(contents: String) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)

            try peer.send("content-accept", contents)
            try await eventually { side.sent.last == "bad-request" }
            #expect(side.media.shownCamera == nil)

            try peer.acceptVideo()
            try await eventually { side.isShowing }
            expectNoTrouble(side)
        }

        @Test
        func `An answer the engine refuses leaves the offer open`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            side.media.refuse(.applyAnswer)

            try peer.acceptVideo()
            try await eventually { side.sent.last == "bad-request" }

            try peer.acceptVideo()
            try await eventually { side.isShowing }
            expectNoTrouble(side)
        }

        @Test(arguments: [true, false])
        func `When the peer refuses the answer to its video, that is rejected and the camera goes off`(hasReply: Bool) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video())
            try await eventually { side.sent.contains("content-accept 1") }
            side.turnCameraOn()
            side.media.receiveFrame()
            try await eventually { side.isShowing && side.peerPicture != nil }

            if hasReply {
                try peer.answer(side.requestID(of: "content-accept 1"), error: "<error type='modify'><bad-request xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>")
            } else {
                try await eventually { side.clock.pendingCount == 1 }
                side.clock.advance(by: .seconds(31))
            }

            // The rejection is queued before the problem is reported, but can be sent after it.
            try await eventually { side.problems == [.unusable] && side.sent.last == "content-reject 1" }
            #expect(side.media.shownCamera == nil)
            #expect(side.peerPicture == nil)
            expectNoTrouble(side)
        }
    }

    @MainActor
    struct Restarts {
        enum Moment: CaseIterable {
            case long, crossing
        }

        /// The peer sees nothing of how the engine got its open offer out of the way. An error to its late answer would end a
        /// call with Conversations.
        @Test(arguments: [true, false], Moment.allCases)
        func `A restart of ICE while a video is unanswered works, and so does the late answer`(isOwn: Bool, moment: Moment) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            try peer.answer(side.requestID(of: "content-add 1"))

            if isOwn {
                side.negotiation?.restartICE()
                try await eventually { side.sent.last == "restart side2" }
                #expect(side.media.activeVideos.isEmpty)
                if moment == .crossing { try peer.acceptVideo() }
                try peer.answer(side.requestID(of: "restart side2"))
                try peer.send("transport-info", CallXML.update("peer2", candidates: 1))
            } else {
                try peer.send("transport-info", CallXML.update("peer2", candidates: 1))
                // Written before the peer's own restart, with the credentials it had.
                if moment == .crossing { try peer.acceptVideo() }
            }
            try await eventually { side.media.peerUfrags == ["peer2"] }
            if moment == .long { try peer.acceptVideo(ufrag: "peer2") }

            try await eventually { side.isShowing && side.sent.last == "unmute 1" }
            #expect(side.media.activeVideos == ["1"])
            #expect(side.media.peerUfrags == ["peer2"])
            #expect(!side.sent.contains("bad-request"))
            #expect(side.sent.count { $0.hasPrefix("content-add") } == 1)
            expectNoTrouble(side)
        }

        @Test
        func `A video rejected after a restart stays unused, and the next one takes its place`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            try peer.send("transport-info", CallXML.update("peer2"))
            try await eventually { side.media.peerUfrags == ["peer2"] }

            try peer.send("content-reject", CallXML.reference("1", creator: "responder"))
            try await eventually { side.problems == [.notTaken] }
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 1" }
            try peer.acceptVideo(ufrag: "peer2")

            try await eventually { side.isShowing }
            #expect(side.media.videos == ["1"])
            expectNoTrouble(side)
        }

        @Test
        func `A video the peer adds during an own restart is taken after it`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.negotiation?.restartICE()
            try await eventually { side.sent.last == "restart side2" }

            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video())
            side.turnCameraOn()
            try await eventually { side.sent.last == "result" }
            await leaveTimeForUnwantedWork()
            #expect(!side.sent.contains { $0.hasPrefix("content-") })
            try peer.answer(side.requestID(of: "restart side2"))
            try peer.send("transport-info", CallXML.update("peer2", candidates: 1))

            // The answer is written in the background, which can take longer than the camera does to show.
            try await eventually { side.isShowing && side.sent.contains("content-accept 1") }
            #expect(side.media.videos == ["1"])
            expectNoTrouble(side)
        }

        @Test
        func `A restart names the videos of the session`() async throws {
            let (caller, callee) = try await CallSide.connected()
            caller.turnCameraOn()
            try await eventually { caller.isShowing }

            caller.negotiation?.restartICE()
            try await eventually { caller.lastSaid == "restart caller2" && callee.sent.last == "result" }
            callee.find("callee2")

            try await eventually { caller.media.peerUfrags == ["callee2"] }
            #expect(caller.isShowing)
            #expect(callee.media.activeVideos == ["1"])
            expectNoTrouble(caller, callee)
        }
    }

    @MainActor
    struct PeerVideos {
        @Test
        func `The peer's picture begins with its first frame, ends when it mutes, and begins again with the next frame after`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video())
            try await eventually { side.sent.last == "mute 1" }
            #expect(side.peerPicture == nil)

            side.media.receiveFrame()
            try await eventually { side.peerPicture != nil }
            for info in ["<mute xmlns='urn:xmpp:jingle:apps:rtp:info:1' name='1' creator='initiator'/>", "<mute xmlns='urn:xmpp:jingle:apps:rtp:info:1'/>"] {
                try peer.send("session-info", info)
                try await eventually { side.peerPicture == nil }
                // The black frames that follow a stop are none of the picture.
                side.media.receiveFrame()
                try peer.send("session-info", "<unmute xmlns='urn:xmpp:jingle:apps:rtp:info:1' name='1'/>")
                await leaveTimeForUnwantedWork()
                #expect(side.peerPicture == nil)
                side.media.receiveFrame()
                try await eventually { side.peerPicture != nil }
            }
            #expect(side.camera == nil)
            expectNoTrouble(side)
        }

        @Test(arguments: [
            (JingleXML.bundle("0", "0") + CallXML.video(name: "0"), "bad-request"), (JingleXML.bundle("1") + CallXML.video(), "bad-request"),
            (JingleXML.bundle("0", "1", "9") + CallXML.video(), "bad-request"),
            (JingleXML.bundle("0", "1") + CallXML.audio().replacing("name='0'", with: "name='1'"), "content-reject 1")
        ])
        func `An added content that does not fit the call is turned down`(contents: String, answer: String) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())

            try peer.send("content-add", contents)

            try await eventually { side.sent.last == answer }
            #expect(side.media.calls == [.applyOffer, .makeAnswer])
            expectNoTrouble(side)
        }

        @Test
        func `A second video is rejected and the first one goes on`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video())
            try await eventually { side.sent.last == "mute 1" }

            try peer.send("content-add", JingleXML.bundle("0", "1", "2") + CallXML.video(name: "2"))

            try await eventually { side.sent.last == "content-reject 2" }
            #expect(side.media.activeVideos == ["1"])
            expectNoTrouble(side)
        }

        @Test(arguments: [ScriptedCallMedia.Call.applyOffer, .makeAnswer])
        func `A video the engine cannot use is rejected and leaves the call as it was`(call: ScriptedCallMedia.Call) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.media.refuse(call)

            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video())

            try await eventually { side.sent.last == "content-reject 1" }
            #expect(side.media.isStable)
            #expect(side.media.videos.isEmpty)
            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video())
            try await eventually { side.sent.last == "mute 1" }
            expectNoTrouble(side)
        }

        @Test
        func `A removed video is gone at once, and a late answer does not bring it back`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            try peer.acceptVideo()
            side.media.receiveFrame()
            try await eventually { side.isShowing }

            try peer.send("content-remove", CallXML.reference("1", creator: "responder"))
            try peer.acceptVideo()

            try await eventually { side.sent.last == "bad-request" }
            #expect(side.problems == [.endedByPeer])
            #expect(side.media.shownCamera == nil)
            #expect(side.peerPicture == nil)
            #expect(!side.sent.contains("mute 1"))
            #expect(side.failures.isEmpty)
        }

        @Test
        func `Taking the audio away ends the call`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())

            try peer.send("content-remove", CallXML.reference("0"))

            try await eventually { side.failures.map(\.condition) == [.success] && side.sent.last == "result" }
        }

        @Test(arguments: ["content-remove", "content-modify"])
        func `A change of a content the call does not have is refused`(action: String) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())

            try peer.send(action, CallXML.reference("7"))

            try await eventually { side.sent.last == "item-not-found" }
        }

        @Test
        func `A video call is taken with its picture and without the own camera`() async throws {
            let side = try CallSide("side")

            _ = try await ScriptedCaller.calling(side, contents: JingleXML.bundle("1", "0") + CallXML.video() + CallXML.audio())

            try await eventually { side.sent.last == "mute 1" }
            #expect(side.media.activeVideos == ["1"])
            #expect(side.media.shownCamera == nil)
            side.media.receiveFrame()
            try await eventually { side.peerPicture != nil }
            expectNoTrouble(side)
        }
    }

    /// What Conversations and Dino do that Ducko does not.
    @MainActor
    struct OtherApps {
        /// Dino bundles nothing, names every content's creator as the initiator, and adds its camera for itself alone.
        private static func addedByDino(to side: CallSide) async throws -> ScriptedCaller {
            let dino = try await ScriptedCaller.called(by: side)
            try dino.send("session-accept", CallXML.audio(setup: "active"))
            try await eventually { side.media.isStable && side.media.applied.count == 1 }
            try dino.send("content-add", CallXML.video(name: "video", senders: "responder", ufrag: "dino2"))
            try await eventually { side.sent.last == "content-accept video" }
            return dino
        }

        @Test
        func `A camera joins the video that lets only the peer send once the peer agreed to both`() async throws {
            let side = try CallSide("side")
            let dino = try await Self.addedByDino(to: side)
            side.media.receiveFrame(in: "video")
            try await eventually { side.peerPicture != nil }

            side.turnCameraOn()
            try await eventually { side.sent.last == "content-modify video" }
            await leaveTimeForUnwantedWork()
            #expect(side.media.shownCamera == nil)
            try dino.answer(side.requestID(of: "content-modify video"))

            try await eventually { side.isShowing && side.sent.last == "unmute video" }
            #expect(side.media.peerUfrags == ["peer1", "dino2"])
            side.negotiation?.restartICE()
            await leaveTimeForUnwantedWork()
            #expect(side.sent.last == "unmute video")
            expectNoTrouble(side)
        }

        @Test
        func `A peer that cannot take a picture while it sends one keeps the camera off`() async throws {
            let side = try CallSide("side")
            let dino = try await Self.addedByDino(to: side)
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-modify video" }

            try dino.answer(side.requestID(of: "content-modify video"), error: "<error type='cancel'><feature-not-implemented xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>")

            try await eventually { side.problems == [.notBothWays] }
            #expect(side.media.shownCamera == nil)
            #expect(side.camera?.isClosed == true)
            #expect(side.media.activeVideos == ["video"])
            expectNoTrouble(side)
        }

        @Test
        func `Candidates for an added video without a bundle go both ways`() async throws {
            let side = try CallSide("side")
            let dino = try await ScriptedCaller.called(by: side)
            try dino.send("session-accept", CallXML.audio(setup: "active"))
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 1" }

            side.negotiation?.receive(CallICECandidate(contentName: "1", line: "\(JingleXML.hostCandidateLine) ufrag side1"))
            try dino.send("transport-info", CallXML.update("dino2", candidates: 1, name: "1"))
            try await eventually { side.sent.last == "result" }
            #expect(side.sent.contains("candidate side1"))
            #expect(side.media.candidates.isEmpty)
            try dino.send("content-accept", CallXML.video(senders: "initiator", setup: "active", ufrag: "dino2"))

            try await eventually { side.isShowing && side.media.candidates == ["dino2"] }
            expectNoTrouble(side)
        }

        /// Dino narrows an offer to the side that offers. Conversations widens one to both, without a word about `senders`.
        @Test(arguments: ["initiator", nil])
        func `A change of a pending offer that still lets this side send does no harm`(senders: String?) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.called(by: side)
            try peer.send("session-accept", CallXML.bundle + CallXML.audio(setup: "active"))
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 1" }

            try peer.send("content-modify", CallXML.reference("1", senders: senders))
            try peer.acceptVideo(creator: "initiator", senders: senders)

            try await eventually { side.isShowing }
            side.media.receiveFrame()
            await leaveTimeForUnwantedWork()
            #expect((side.peerPicture == nil) == (senders != nil))
            // Dino's own camera goes on.
            try peer.send("content-modify", CallXML.reference("1", senders: "both"))
            try await eventually { side.sent.last == "result" }
            side.media.receiveFrame()
            try await eventually { side.peerPicture != nil }
            expectNoTrouble(side)
        }

        @Test
        func `A video that no longer lets this side send turns the camera off for good`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.offeredVideo(by: side)
            try peer.acceptVideo()
            try await eventually { side.isShowing }

            try peer.send("content-modify", CallXML.reference("1", creator: "responder", senders: "initiator"))
            try await eventually { side.problems == [.endedByPeer] }
            #expect(side.media.shownCamera == nil)
            try peer.send("content-modify", CallXML.reference("1", creator: "responder", senders: "both"))

            try await eventually { side.sent.last == "mute 1" }
            #expect(side.media.shownCamera == nil)
            expectNoTrouble(side)
        }

        enum Role: CaseIterable {
            case initiator, responder
        }

        /// Both sides ask at once who may send. The same wish needs no decision, and otherwise the initiator's counts.
        @Test(arguments: Role.allCases, [true, false])
        func `Crossed changes of who sends are settled as the initiator has it`(role: Role, isSame: Bool) async throws {
            let side = try CallSide("side")
            let party = role == .initiator ? "responder" : "initiator"
            let peer: ScriptedCaller
            if role == .initiator {
                peer = try await ScriptedCaller.called(by: side)
                try peer.send("session-accept", CallXML.bundle + CallXML.audio(setup: "active"))
            } else {
                peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            }
            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video(creator: party, senders: party))
            try await eventually { side.sent.last == "content-accept 1" }
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-modify 1" }

            try peer.send("content-modify", CallXML.reference("1", creator: party, senders: isSame ? "both" : party))

            try await eventually { side.sent.last != "content-modify 1" }
            #expect(side.sent.contains("tie-break") == (role == .initiator && !isSame))
            let tieBreak = "<error type='cancel'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/><tie-break xmlns='urn:xmpp:jingle:errors:1'/></error>"
            try peer.answer(side.requestID(of: "content-modify 1"), error: role == .responder && !isSame ? tieBreak : nil)
            if role == .responder, !isSame {
                try await eventually { side.problems == [.notBothWays] }
            } else {
                try await eventually { side.isShowing }
            }
            expectNoTrouble(side)
        }

        @Test
        func `The audio always goes both ways`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())

            try peer.send("content-modify", CallXML.reference("0", senders: "initiator"))

            try await eventually { side.sent.last == "feature-not-implemented" }
        }
    }
}
