import CoreVideo
import DuckoTestSupport
import Synchronization
import Testing
@preconcurrency import WebRTC
@testable import DuckoCore
@testable import DuckoMedia
@testable import DuckoXMPP

/// Videos of a call with the real engine, negotiation and signalling, and cameras that are programs.
@MainActor
struct CallVideoTests {
    // MARK: - Cameras

    @Test(arguments: [true, false])
    func `cameras go on, switch and go off on both sides in one video, and the last picture is black`(isBundled: Bool) async throws {
        let call = try await NegotiatedCall(isBundled: isBundled)
        call.caller.turnCameraOn()
        try await soon("The caller's camera does not arrive") { call.callee.seen?.color == .blue }
        #expect(call.caller.seen == nil)
        call.callee.turnCameraOn("synthetic-2")
        try await soon("The callee's camera does not arrive") { call.caller.seen?.color == .orange }

        call.caller.camera?.choose("synthetic-2")
        try await soon("The other camera does not arrive") { call.callee.seen?.color == .orange }

        // Kept from before the stop, since the picture ends with it.
        let last = try #require(call.callee.seen)
        call.caller.turnCameraOff()
        try await soon("The last picture is not black") { last.color == .black }
        try await soon("The callee still sees a picture") { call.callee.seen == nil }
        try await Task.sleep(for: .seconds(1))
        #expect(last.color == .black)
        let frames = (last.frames, call.caller.seen?.frames ?? 0)
        try await Task.sleep(for: .milliseconds(500))
        #expect(last.frames == frames.0)
        #expect(try #require(call.caller.seen).frames > frames.1)

        let actions = call.caller.actions.filter { $0 != "session-info" && $0 != "transport-info" }
        call.caller.turnCameraOn()
        try await soon("The caller's camera does not come back") { call.callee.seen?.color == .blue }
        #expect(call.caller.actions.filter { $0 != "session-info" && $0 != "transport-info" } == actions)
        #expect(try await call.caller.offeredVideos() == 1)
        #expect(try await call.callee.offeredVideos() == 1)
        try await call.expectTone()
        call.expectNoTrouble()
        call.close()
    }

    @Test(arguments: [true, false])
    func `two cameras at the same moment share one video`(isBundled: Bool) async throws {
        let call = try await NegotiatedCall(isBundled: isBundled)
        for side in [call.caller, call.callee] {
            side.held = ["all"]
        }
        call.caller.turnCameraOn("synthetic-1")
        call.callee.turnCameraOn("synthetic-2")
        try await soon("Not both sides offered") { call.caller.actions.contains("content-add") && call.callee.actions.contains("content-add") }
        for side in [call.caller, call.callee] {
            side.held = []
        }

        try await soon("Not both cameras arrive") { call.callee.seen?.color == .blue && call.caller.seen?.color == .orange }

        #expect(try await call.caller.offeredVideos() == 1)
        #expect(try await call.callee.offeredVideos() == 1)
        try await call.expectTone()
        call.expectNoTrouble()
        call.close()
    }

    /// The engine crops a picture of another shape than its source is set up for.
    @Test func `a camera's picture goes out whole in any shape, in at most 1280 by 720 pixels or 720 by 1280`() async throws {
        let side = try CallSide()
        let factory = RTCPeerConnectionFactory(audioDevice: side.session.audio)
        let source = factory.videoSource()
        let sent = PeerPicture(track: factory.videoTrack(with: source, trackId: "camera")) {}
        let camera = VideoPicture()
        let feed = VideoFeed(.camera)
        feed.use(source)
        feed.show(camera, in: "1")

        for (size, expected) in [
            (CGSize(width: 1280, height: 960), CGSize(width: 960, height: 720)), (CGSize(width: 640, height: 480), CGSize(width: 640, height: 480)),
            (CGSize(width: 1920, height: 1080), CGSize(width: 1280, height: 720)), (CGSize(width: 1080, height: 1920), CGSize(width: 720, height: 1280))
        ] {
            let buffer = try RTCCVPixelBuffer(pixelBuffer: #require(CVPixelBuffer.black(width: Int(size.width), height: Int(size.height))))
            // The engine drops frames that come faster than the camera's.
            for _ in 0 ..< 10 where sent.picture.size != expected {
                camera.show(RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: RTCVideoFrame.now))
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(sent.picture.size == expected)
        }
        sent.end()
        feed.end()
        side.session.close()
    }

    // MARK: - Answers

    @Test(arguments: [true, false])
    func `a rejected video leaves the audio alone, and another try arrives`(isBundled: Bool) async throws {
        let call = try await NegotiatedCall(isBundled: isBundled)
        call.caller.held = ["content-add"]
        call.caller.turnCameraOn()
        try await soon("The caller did not offer") { call.caller.actions.contains("content-add") }
        try call.caller.receive("content-reject", "<content creator='initiator' name='1'/>")
        try await soon("The caller's camera stays on") { call.caller.problems == [.notTaken] }

        #expect(try await call.caller.offeredVideos() == 0)
        try await call.expectTone()
        call.caller.dropHeld()
        call.caller.turnCameraOn()
        try await soon("The picture does not arrive") { call.callee.seen?.color == .blue }
        #expect(try await call.caller.offeredVideos() == 1)
        call.close()
    }

    /// The answer can be on its way already, or its user can take their time.
    @Test(arguments: [true, false], [true, false])
    func `a restart of ICE while a video is unanswered keeps the tone, and the late answer brings the picture`(isOwn: Bool, isCrossing: Bool) async throws {
        let call = try await NegotiatedCall()
        let callee = call.callee
        let restarting = isOwn ? call.caller : callee
        if isCrossing { callee.held = ["all"] } else { callee.asksAboutVideos = true }
        call.caller.turnCameraOn()
        try await soon("The video did not get to the callee") { isCrossing ? callee.actions.contains("content-accept") : callee.questions.count == 1 }
        let before = try await call.pathCredentials()
        try #require(!before.isEmpty)
        let actions = restarting.actions.count

        restarting.negotiation.restartICE()
        try await soon("Nobody restarted") { restarting.actions.dropFirst(actions).contains("transport-info") }
        callee.held = []
        try await soon("The media still takes the old path") {
            let credentials = try await call.pathCredentials()
            return !credentials.isEmpty && credentials.isDisjoint(with: before)
        }
        if !isCrossing {
            try await call.expectTone()
            #expect(callee.seen == nil)
            callee.asksAboutVideos = false
        }

        try await soon("The picture does not arrive") { callee.seen?.color == .blue }
        try await call.expectTone()
        #expect(try await call.caller.offeredVideos() == 1)
        #expect(!call.caller.media.connectionStates.contains(.failed))
        call.expectNoTrouble()
        call.close()
    }

    @Test func `a video whose codecs the engine does not have is rejected, and the next one works`() async throws {
        let call = try await NegotiatedCall()
        let fingerprint = Array(repeating: "AB", count: 32).joined(separator: ":")
        let video = JingleXML.bundle("0", "1") + """
        <content creator='initiator' name='1'>\
        <description xmlns='urn:xmpp:jingle:apps:rtp:1' media='video'><payload-type id='98' name='theora' clockrate='90000'/><rtcp-mux/></description>\
        <transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='abcd' pwd='0123456789abcdefghijkl'>\
        <fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='sha-256' setup='actpass'>\(fingerprint)</fingerprint></transport></content>
        """

        try call.callee.receive("content-add", video)
        try await soon("The video was not rejected") { call.callee.actions.last == "content-reject" }

        try await call.expectTone()
        call.caller.turnCameraOn()
        try await soon("The picture does not arrive") { call.callee.seen?.color == .blue }
        #expect(try await call.callee.offeredVideos() == 1)
        call.expectNoTrouble()
        call.close()
    }

    // MARK: - Descriptions

    @Test func `an offer has VP8, and H.264 at level 5.2`() async throws {
        let side = try CallSide()
        try await side.session.useNetwork(CallNetworkAccess(servers: [], allowsDirectConnection: true))
        try await side.session.addVideo(for: .camera, inPlaceOf: nil)

        let offer = try await side.session.makeOffer(restartingICE: false)

        let lines = offer.components(separatedBy: "\r\n")
        let codecs = Set(lines.filter { $0.hasPrefix("a=rtpmap:") }.compactMap { $0.split(separator: " ").last?.split(separator: "/").first })
        #expect(codecs.isSuperset(of: ["VP8", "VP9", "AV1", "H264"]))
        let levels = lines.compactMap { $0.firstMatch(of: /profile-level-id=[0-9a-f]{4}([0-9a-f]{2})/)?.output.1 }
        #expect(!levels.isEmpty && levels.allSatisfy { $0 == "34" })
        side.session.close()
    }
}
