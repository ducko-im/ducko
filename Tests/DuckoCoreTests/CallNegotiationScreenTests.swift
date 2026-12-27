import DuckoTestSupport
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

@MainActor
private func expectNoTrouble(_ sides: CallSide..., sourceLocation: SourceLocation = #_sourceLocation) {
    for side in sides {
        #expect(side.media.brokenRules.isEmpty, sourceLocation: sourceLocation)
        #expect(side.failures.isEmpty, sourceLocation: sourceLocation)
        #expect(side.problems.isEmpty && side.screenProblems.isEmpty, sourceLocation: sourceLocation)
    }
}

private extension CallSide {
    /// Whether the peer gets the picture of the camera that is on.
    var isShowing: Bool {
        media.shownCamera != nil && media.shownCamera === camera?.picture && camera?.isClosed == false && isCameraShown
    }

    /// Whether the peer gets the picture of the screen that is shared.
    var isSharing: Bool {
        media.sharedScreen != nil && media.sharedScreen === screen?.picture && screen?.isClosed == false && isScreenShown
    }

    var contentActions: [String] {
        sent.filter { $0.hasPrefix("content-") }
    }
}

private extension ScriptedCaller {
    /// Takes the video `name`, which `side` added.
    func acceptVideo(_ name: String = "1", creator: String = "responder", category: String? = nil, after names: [String] = ["0"]) throws {
        try send("content-accept", JingleXML.bundle(names + [name]) + CallXML.video(name: name, creator: creator, category: category, setup: "active"))
    }

    /// Adds a video of this app, and waits until `side` took it.
    func addVideo(_ name: String = "1", category: String? = nil, group: String = JingleXML.bundle("0", "1")) async throws {
        try send("content-add", group + CallXML.video(name: name, category: category))
        try await eventually { side.sent.last == "mute \(name)" }
    }
}

enum CallNegotiationScreenTests {
    // MARK: - Two Videos

    @MainActor
    struct TwoVideos {
        @Test(arguments: [JingleParty.initiator, .responder], [true, false])
        func `camera and screen each get a video of their own, in either order, and neither touches the other`(party: JingleParty, cameraFirst: Bool) async throws {
            let (caller, callee) = try await CallSide.connected(twoVideos: true)
            let side = party == .initiator ? caller : callee
            let peer = party == .initiator ? callee : caller

            if cameraFirst { side.turnCameraOn() } else { side.share() }
            try await eventually { cameraFirst ? side.isShowing : side.isSharing }
            if cameraFirst { side.share() } else { side.turnCameraOn() }
            try await eventually { side.isShowing && side.isSharing }

            #expect(side.contentActions == ["content-add 1", "content-add 2"])
            #expect(side.media.calls.filter { if case .addVideo = $0 { true } else { false } } == (cameraFirst ? [.addVideo(.camera), .addVideo(.screen)] : [.addVideo(.screen), .addVideo(.camera)]))
            #expect(side.media.screenVideo == (cameraFirst ? "2" : "1"))
            for name in ["1", "2"] {
                peer.media.receiveFrame(in: name)
            }
            try await eventually { peer.peerPicture != nil && peer.peerScreen != nil }
            #expect(peer.peerPicture === peer.media.peerPicture(in: cameraFirst ? "1" : "2"))

            side.stopSharing()
            #expect(side.media.sharedScreen == nil)
            #expect(side.isShowing)
            try await eventually { peer.peerScreen == nil }
            #expect(peer.peerPicture != nil)
            expectNoTrouble(caller, callee)
        }

        @Test func `both sides share in the one video for screens`() async throws {
            let (caller, callee) = try await CallSide.connected(twoVideos: true)
            caller.share()
            try await eventually { caller.isSharing && callee.sent.contains("mute 1") }

            callee.share()

            try await eventually { callee.isSharing && callee.sent.last == "unmute 1" }
            #expect(callee.contentActions == ["content-accept 1"])
            #expect(caller.media.videos == ["1"])
            #expect(caller.isSharing)
            expectNoTrouble(caller, callee)
        }

        enum Crossing: CaseIterable {
            case cameraAndScreen, screenAndCamera, screens, everything
        }

        @Test(arguments: Crossing.allCases)
        func `what both sides add at the same moment ends up in one video for cameras and one for screens`(crossing: Crossing) async throws {
            let (caller, callee) = try await CallSide.connected(twoVideos: true)
            for side in [caller, callee] {
                side.isHeld = true
            }
            if crossing != .screenAndCamera, crossing != .screens { caller.turnCameraOn() }
            if crossing != .cameraAndScreen { caller.share() }
            if crossing != .cameraAndScreen, crossing != .screens { callee.turnCameraOn() }
            if crossing != .screenAndCamera { callee.share() }
            try await eventually { caller.sent == ["content-add 1"] && callee.sent == ["content-add 1"] }

            for side in [caller, callee] {
                side.isHeld = false
            }

            try await eventually {
                [caller, callee].allSatisfy { side in
                    side.isShowing == (side.camera != nil) && side.isSharing == (side.screen != nil) && side.negotiation?.isWorking == false
                }
            }
            #expect(caller.sent.contains("tie-break"))
            #expect(caller.media.videos.count == (crossing == .screens ? 1 : 2))
            #expect(caller.media.videos == callee.media.videos)
            for (own, other) in [(caller, callee), (callee, caller)] where own.screen != nil && other.screen != nil {
                #expect(own.media.screenVideo == other.media.screenVideo)
            }
            expectNoTrouble(caller, callee)
        }

        @Test func `a rejected screen is told, and the camera goes on`() async throws {
            let side = try CallSide("side", peerTakesTwoVideos: true)
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 1" }
            try peer.acceptVideo(category: "speaker")
            try await eventually { side.isShowing }
            side.share()
            try await eventually { side.sent.last == "content-add 2" }

            try peer.send("content-reject", CallXML.reference("2", creator: "responder"))

            try await eventually { side.screenProblems == [.notTaken] }
            #expect(side.isShowing)
            #expect(side.problems.isEmpty)
            #expect(side.media.videos == ["1"])
            #expect(side.media.brokenRules.isEmpty)
        }

        @Test func `a second video of the same kind is rejected`() async throws {
            let side = try CallSide("side", peerTakesTwoVideos: true)
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            try await peer.addVideo(category: "slides")

            try peer.send("content-add", JingleXML.bundle("0", "1", "2") + CallXML.video(name: "2", category: "slides"))
            try await eventually { side.sent.last == "content-reject 2" }
            try await peer.addVideo("2", category: "speaker", group: JingleXML.bundle("0", "1", "2"))

            #expect(side.media.activeVideos == ["1", "2"])
            expectNoTrouble(side)
        }

        @Test func `a video call with a camera and a screen is taken with both`() async throws {
            let side = try CallSide("side", peerTakesTwoVideos: true)

            _ = try await ScriptedCaller.calling(
                side, contents: JingleXML.bundle("0", "1", "2") + CallXML.audio() + CallXML.video(category: "slides") + CallXML.video(name: "2", category: "speaker")
            )

            try await eventually { side.sent.last == "mute 2" }
            side.media.receiveFrame(in: "1")
            side.media.receiveFrame(in: "2")
            try await eventually { side.peerPicture != nil && side.peerScreen != nil }
            #expect(side.peerScreen === side.media.peerPicture(in: "1"))
            expectNoTrouble(side)
        }

        /// The two videos come one after the other, and the second can arrive while the engine is still busy with a restart.
        @Test func `two videos the peer adds during an own restart are both taken after it`() async throws {
            let side = try CallSide("side", peerTakesTwoVideos: true)
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.negotiation?.restartICE()
            try await eventually { side.sent.last == "restart side2" }

            try peer.send("content-add", JingleXML.bundle("0", "1") + CallXML.video(category: "speaker"))
            try peer.send("content-add", JingleXML.bundle("0", "1", "2") + CallXML.video(name: "2", category: "slides"))
            try peer.answer(side.requestID(of: "restart side2"))
            try peer.send("transport-info", CallXML.update("peer2", candidates: 1))

            try await eventually { side.contentActions == ["content-accept 1", "content-accept 2"] }
            #expect(side.media.activeVideos == ["1", "2"])
            expectNoTrouble(side)
        }

        /// The peer counts its own acceptance in the bundle at once.
        @Test func `a screen the peer adds while its last answer waits for a restart is taken`() async throws {
            let side = try CallSide("side", peerTakesTwoVideos: true)
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 1" }
            side.negotiation?.restartICE()
            try await eventually { side.sent.last == "restart side2" }

            try peer.acceptVideo(category: "speaker")
            try peer.send("content-add", JingleXML.bundle("0", "1", "2") + CallXML.video(name: "2", category: "slides"))
            try peer.answer(side.requestID(of: "restart side2"))
            try peer.send("transport-info", CallXML.update("peer2", candidates: 1))

            try await eventually { side.isShowing && side.contentActions == ["content-add 1", "content-accept 2"] }
            #expect(side.media.activeVideos == ["1", "2"])
            expectNoTrouble(side)
        }
    }

    // MARK: - One Video

    @MainActor
    struct OneVideo {
        @Test(arguments: [true, false])
        func `the screen takes the place of the camera without another word, and hands it back`(isPeerShowing: Bool) async throws {
            let (caller, callee) = try await CallSide.connected()
            caller.turnCameraOn()
            try await eventually { caller.isShowing && caller.sent.contains("unmute 1") && callee.sent.contains("mute 1") }
            if isPeerShowing {
                callee.turnCameraOn()
                try await eventually {
                    caller.media.receiveFrame()
                    return callee.isShowing && caller.peerPicture != nil
                }
            }
            let sent = caller.sent.filter { $0 != "result" }
            let descriptions = caller.media.calls.count

            caller.share()
            try await eventually { caller.isSharing }
            #expect(caller.media.screenVideo == "1")
            #expect(caller.media.shownCamera == nil)
            caller.stopSharing()

            #expect(caller.media.sharedScreen == nil)
            #expect(caller.media.shownCamera === caller.camera?.picture)
            try await eventually { caller.negotiation?.isWorking == false }
            await leaveTimeForUnwantedWork()
            #expect(caller.sent.filter { $0 != "result" } == sent)
            #expect(caller.media.calls.count == descriptions)
            #expect((caller.peerPicture != nil) == isPeerShowing)
            #expect(callee.isShowing == isPeerShowing)
            expectNoTrouble(caller, callee)
        }

        @Test func `a screen without a camera adds the video, and mutes it when sharing stops`() async throws {
            let (caller, callee) = try await CallSide.connected()

            caller.share()
            try await eventually { caller.isSharing && caller.sent.last == "unmute 1" }
            callee.media.receiveFrame()
            try await eventually { callee.peerScreen != nil }
            #expect(callee.peerPicture == nil)
            caller.stopSharing()

            #expect(caller.media.sharedScreen == nil)
            try await eventually { caller.sent.last == "mute 1" && callee.peerScreen == nil }
            caller.turnCameraOn()
            try await eventually { caller.isShowing && caller.sent.last == "unmute 1" }
            #expect(caller.contentActions == ["content-add 1"])
            expectNoTrouble(caller, callee)
        }

        /// The other app wins, since it placed the call, and takes one video for whatever either side shows.
        @Test func `a screen that loses against the peer's camera ends up in that camera's video`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.share()
            try await eventually { side.sent.last == "content-add 1" }

            try peer.send("content-add", JingleXML.bundle("0", "video") + CallXML.video(name: "video"))
            try peer.answer(side.requestID(of: "content-add 1"), error: "<error type='cancel'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/><tie-break xmlns='urn:xmpp:jingle:errors:1'/></error>")

            try await eventually { side.isSharing && side.sent.last == "unmute video" }
            #expect(side.media.screenVideo == "video")
            #expect(side.contentActions == ["content-add 1", "content-accept video"])
            side.media.receiveFrame(in: "video")
            try await eventually { side.peerPicture != nil }
            side.stopSharing()
            await leaveTimeForUnwantedWork()
            #expect(side.peerPicture != nil)
            expectNoTrouble(side)
        }

        /// The category says what each side shows itself. Conversations knows none.
        @Test func `the camera of a peer in the video that was added for the screen is a camera`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.share()
            try await eventually { side.sent.last == "content-add 1" }
            try peer.acceptVideo()
            try await eventually { side.isSharing }

            side.media.receiveFrame()

            try await eventually { side.peerPicture != nil }
            #expect(side.peerScreen == nil)
            expectNoTrouble(side)
        }

        @Test(arguments: [("slides", true), ("speaker", false), ("alt", false), ("unheard-of", false), (nil, false)] as [(String?, Bool)])
        func `the peer's only video is a screen when it says so, and a camera otherwise`(category: String?, isScreen: Bool) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())

            try await peer.addVideo(category: category)
            side.media.receiveFrame()

            try await eventually { side.peerPicture != nil || side.peerScreen != nil }
            #expect((side.peerScreen != nil) == isScreen)
            expectNoTrouble(side)
        }

        @Test(arguments: [true, false], [true, false])
        func `what the user turned on in the place of a picture the engine still prepared is offered`(isScreenFirst: Bool, engineRefuses: Bool) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            let hold = side.media.holdNextCall()
            if isScreenFirst { side.share() } else { side.turnCameraOn() }
            try await eventually { side.media.isHeld }
            if engineRefuses { side.media.refuse(.makeOffer(restartingICE: false)) }

            if isScreenFirst {
                side.stopSharing()
                side.turnCameraOn()
            } else {
                side.turnCameraOff()
                side.share()
            }
            await hold.signal()
            try await eventually { side.contentActions == ["content-add 1"] }
            try peer.acceptVideo()

            try await eventually { isScreenFirst ? side.isShowing : side.isSharing }
            #expect(side.categories(in: "content-add") == [isScreenFirst ? "speaker" : "slides"])
            #expect(side.media.videos == ["1"])
            expectNoTrouble(side)
        }

        @Test func `a peer that takes no picture any more ends the screen and the camera behind it`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 1" }
            try peer.acceptVideo()
            side.share()
            try await eventually { side.isSharing }

            try peer.send("content-modify", CallXML.reference("1", creator: "responder", senders: "initiator"))

            try await eventually { side.screenProblems == [.endedByPeer] && side.problems == [.endedByPeer] }
            #expect(side.media.sharedScreen == nil && side.media.shownCamera == nil)
            #expect(!side.sent.contains("content-modify 1"))
            #expect(side.media.brokenRules.isEmpty)
        }
    }

    // MARK: - Withdrawal

    @MainActor
    struct Withdrawn {
        /// What can arrive after the user stopped sharing. None of it may bring the screen back.
        enum Late: CaseIterable {
            case answer, answerAfterRestart, crossedOffer, rollBack, engine
        }

        @Test(arguments: Late.allCases, [true, false])
        func `a screen that was withdrawn never shows, whatever comes late`(late: Late, twoVideos: Bool) async throws {
            let side = try CallSide("side", peerTakesTwoVideos: twoVideos)
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            let hold = late == .engine ? side.media.holdNextCall() : nil
            side.share()
            if let hold {
                try await eventually { side.media.isHeld }
                side.stopSharing()
                await hold.signal()
                try await eventually { side.media.calls.last == .rollBack }
            } else {
                try await eventually { side.sent.last == "content-add 1" }
                try peer.answer(side.requestID(of: "content-add 1"))
                side.stopSharing()
            }
            #expect(side.media.sharedScreen == nil)

            switch late {
            case .answer: try peer.acceptVideo(category: "slides")
            case .answerAfterRestart:
                try peer.send("transport-info", CallXML.update("peer2", candidates: 1))
                try peer.acceptVideo(category: "slides")
            case .crossedOffer: try await peer.addVideo("2", category: "slides", group: JingleXML.bundle("0", "2"))
            case .rollBack: try peer.send("content-reject", CallXML.reference("1", creator: "responder"))
            case .engine: break
            }

            try await eventually { side.negotiation?.isWorking == false && side.media.isStable }
            await leaveTimeForUnwantedWork()
            #expect(side.media.sharedScreen == nil)
            #expect(!side.isScreenShown)
            #expect(!side.sent.contains { $0.hasPrefix("unmute") })
            expectNoTrouble(side)
        }

        /// How the peer can turn the screen down after the user withdrew it.
        enum LateRefusal: CaseIterable {
            case reject, error, senders
        }

        @Test(arguments: LateRefusal.allCases, [true, false])
        func `a refusal of a screen that was withdrawn leaves the camera on, and that is offered`(refusal: LateRefusal, hadCamera: Bool) async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.share()
            try await eventually { side.sent.last == "content-add 1" }
            if hadCamera { side.turnCameraOn() }
            side.stopSharing()
            if !hadCamera { side.turnCameraOn() }

            switch refusal {
            case .reject: try peer.send("content-reject", CallXML.reference("1", creator: "responder"))
            case .error: try peer.answer(side.requestID(of: "content-add 1"), error: "<error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>")
            case .senders: try peer.send("content-modify", CallXML.reference("1", creator: "responder", senders: "initiator"))
            }
            if refusal != .senders {
                try await eventually { side.contentActions == ["content-add 1", "content-add 1"] }
                #expect(side.categories(in: "content-add") == ["speaker"])
            }
            try peer.acceptVideo()

            try await eventually { side.isShowing }
            expectNoTrouble(side)
        }

        @Test func `an offer that is turned down after the one of a withdrawn screen is not made again`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.share()
            try await eventually { side.sent.last == "content-add 1" }
            side.stopSharing()
            side.turnCameraOn()
            try peer.send("content-reject", CallXML.reference("1", creator: "responder"))
            try await eventually { side.contentActions.count == 2 }

            try peer.send("content-reject", CallXML.reference("1", creator: "responder"))

            try await eventually { side.problems == [.notTaken] }
            await leaveTimeForUnwantedWork()
            #expect(side.contentActions.count == 2)
        }

        @Test func `an engine that hangs keeps no screen on`() async throws {
            let (caller, callee) = try await CallSide.connected(twoVideos: true)
            caller.share()
            try await eventually { caller.isSharing }
            let hold = caller.media.holdNextCall()
            caller.negotiation?.restartICE()
            try await eventually { caller.media.isHeld }

            caller.stopSharing()

            #expect(caller.media.sharedScreen == nil)
            try await eventually { caller.sent.last == "mute 1" }
            await hold.signal()
            expectNoTrouble(caller, callee)
        }

        @Test func `the end of the negotiation takes the screen along`() async throws {
            let side = try CallSide("side")
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.share()
            try await eventually { side.sent.last == "content-add 1" }

            side.negotiation?.close()
            try peer.acceptVideo()

            await leaveTimeForUnwantedWork()
            #expect(side.media.sharedScreen == nil)
        }

        @Test func `the end of the negotiation leaves the engine alone that still prepares a video`() async throws {
            let side = try CallSide("side")
            _ = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            let hold = side.media.holdNextCall()
            side.share()
            try await eventually { side.media.isHeld }

            side.negotiation?.close()
            await hold.signal()

            await leaveTimeForUnwantedWork()
            #expect(!side.media.isHeld)
            #expect(side.media.calls.last == .addVideo(.screen))
        }

        @Test func `without its session a call keeps the screen the peer sees, and gives up the camera it has not taken`() async throws {
            let side = try CallSide("side", peerTakesTwoVideos: true)
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            side.share()
            try await eventually { side.sent.last == "content-add 1" }
            try peer.acceptVideo(category: "slides")
            side.turnCameraOn()
            try await eventually { side.sent.last == "content-add 2" }

            side.negotiation?.sessionLost()

            try await eventually { side.problems == [.signallingLost] }
            #expect(side.screenProblems.isEmpty)
            #expect(side.isSharing)
        }
    }

    // MARK: - Descriptions

    @MainActor
    struct Categories {
        @Test(arguments: [true, false])
        func `an added video says what it is for, and an accepted one repeats it`(isScreen: Bool) async throws {
            let side = try CallSide("side", peerTakesTwoVideos: true)
            let peer = try await ScriptedCaller.calling(side, contents: CallXML.bundle + CallXML.audio())
            if isScreen { side.share() } else { side.turnCameraOn() }
            try await eventually { side.sent.last == "content-add 1" }
            #expect(side.categories(in: "content-add") == [isScreen ? "slides" : "speaker"])
            try peer.acceptVideo(category: isScreen ? "slides" : "speaker")
            try await eventually { side.sent.last == "unmute 1" }

            try await peer.addVideo("2", category: isScreen ? "main" : "slides", group: JingleXML.bundle("0", "1", "2"))

            #expect(side.categories(in: "content-accept") == [isScreen ? "main" : "slides"])
            expectNoTrouble(side)
        }
    }
}
