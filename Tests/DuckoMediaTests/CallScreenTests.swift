import CoreGraphics
import Testing
@preconcurrency import WebRTC
@testable import DuckoCore
@testable import DuckoMedia

/// Shared screens in calls with the real engine, negotiation and signalling.
@MainActor
struct CallScreenTests {
    // MARK: - Two Videos

    @Test(arguments: [true, false])
    func `a camera and a screen arrive at once as two pictures, and stopping the screen leaves the camera alone`(isBundled: Bool) async throws {
        let call = try await NegotiatedCall(isBundled: isBundled, twoVideos: true)
        call.caller.turnCameraOn()
        call.caller.share(size: CGSize(width: 5120, height: 2880))

        try await soon("The camera does not arrive") { call.callee.seen?.color == .blue }
        try await soon("The screen does not arrive") { call.callee.seenScreen?.color == .green }
        #expect(call.callee.seenScreen?.size == CGSize(width: 3840, height: 2160))
        #expect(try await call.caller.offeredVideos() == 2)

        let last = try #require(call.callee.seenScreen)
        call.caller.stopSharing()
        try await soon("The last picture of the screen is not black") { last.color == .black }
        try await soon("The callee still sees a screen") { call.callee.seenScreen == nil }
        let frames = try #require(call.callee.seen).frames
        try await soon("The camera stands still") { (call.callee.seen?.frames ?? 0) > frames + 10 }
        #expect(call.callee.seen?.color == .blue)
        try await call.expectTone()
        call.expectNoTrouble()
        call.close()
    }

    @Test func `when a screen crosses a camera and both sides then add the other, each sees both pictures of the other`() async throws {
        let call = try await NegotiatedCall(twoVideos: true)
        for side in [call.caller, call.callee] {
            side.held = ["all"]
        }
        call.caller.share()
        call.callee.turnCameraOn("synthetic-2")
        try await soon("Not both sides offered") { call.caller.actions.contains("content-add") && call.callee.actions.contains("content-add") }
        for side in [call.caller, call.callee] {
            side.held = []
        }
        call.caller.turnCameraOn("synthetic-1")
        call.callee.share()

        try await soon("Not all pictures arrive") {
            call.callee.seen?.color == .blue && call.caller.seen?.color == .orange
                && call.callee.seenScreen?.color == .green && call.caller.seenScreen?.color == .green
        }

        #expect(try await call.caller.offeredVideos() == 2)
        #expect(try await call.callee.offeredVideos() == 2)
        try await call.expectTone()
        call.expectNoTrouble()
        call.close()
    }

    // MARK: - One Video

    @Test(arguments: [true, false])
    func `with one video the screen replaces the camera, which returns afterwards, while the peer's goes on`(isBundled: Bool) async throws {
        let call = try await NegotiatedCall(isBundled: isBundled)
        call.caller.turnCameraOn()
        call.callee.turnCameraOn("synthetic-2")
        try await soon("Not both cameras arrive") { call.callee.seen?.color == .blue && call.caller.seen?.color == .orange }
        let actions = call.caller.actions

        call.caller.share()
        try await soon("The screen does not arrive") { call.callee.seen?.color == .green }
        try await soon("The screen is not sent in its own size") { call.callee.seen?.size == SyntheticScreenUnit.size }
        call.caller.stopSharing()
        try await soon("The camera does not come back") { call.callee.seen?.color == .blue }

        #expect(call.caller.seen?.color == .orange)
        #expect(call.caller.actions == actions)
        #expect(try await call.caller.offeredVideos() == 1)
        try await call.expectTone()
        call.expectNoTrouble()
        call.close()
    }

    @Test func `a screen that is stopped without a camera leaves a black picture, and the peer's camera goes on`() async throws {
        let call = try await NegotiatedCall()
        call.caller.share()
        try await soon("The screen does not arrive") { call.callee.seenScreen?.color == .green }
        call.callee.turnCameraOn("synthetic-2")
        try await soon("The peer's camera does not arrive") { call.caller.seen?.color == .orange || call.caller.seenScreen?.color == .orange }

        let last = try #require(call.callee.seenScreen)
        call.caller.stopSharing()

        try await soon("The last picture is not black") { last.color == .black }
        try await soon("The callee still sees a screen") { call.callee.seenScreen == nil }
        let peer = try #require(call.caller.seen ?? call.caller.seenScreen)
        let frames = peer.frames
        try await soon("The peer's camera stands still") { peer.frames > frames + 10 }
        #expect(try await call.caller.offeredVideos() == 1)
        call.expectNoTrouble()
        call.close()
    }

    // MARK: - Stills

    @Test func `a screen on which nothing moves is sent again and again`() async throws {
        let call = try await NegotiatedCall(twoVideos: true)
        let unit = ScreenScript()
        call.caller.share(on: unit)
        unit.choose()
        try unit.sendFrame()

        try await soon("The still picture is not repeated") { (call.callee.seenScreen?.frames ?? 0) > 2 }
        #expect(call.callee.seenScreen?.color == .black)
        call.close()
    }

    // MARK: - Descriptions

    private static func codecs(in offer: String) -> [String] {
        let names = offer.components(separatedBy: "\r\n").compactMap { $0.firstMatch(of: /a=rtpmap:\d+ (H264|AV1|VP9|VP8)\//).map { String($0.output.1) } }
        return names.enumerated().filter { !names[..<$0.offset].contains($0.element) }.map(\.element)
    }

    @Test func `a video for a screen prefers H.264, then AV1, VP9 and VP8, and one for a camera keeps the engine's order`() async throws {
        let side = try CallSide()
        try await side.session.useNetwork(CallNetworkAccess(servers: [], allowsDirectConnection: true))
        try await side.session.addVideo(for: .camera, inPlaceOf: nil)
        let camera = try await side.session.makeOffer(restartingICE: false)
        try await side.session.rollBack()

        try await side.session.addVideo(for: .screen, inPlaceOf: nil)
        let screen = try await side.session.makeOffer(restartingICE: false)

        #expect(Self.codecs(in: screen) == ["H264", "AV1", "VP9", "VP8"])
        #expect(Self.codecs(in: camera) == ["H264", "VP8", "VP9", "AV1"])
        side.session.close()
    }
}
