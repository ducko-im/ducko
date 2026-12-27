import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private extension CallDevice {
    /// A device in a call with bob's phone.
    static func onCall(twoVideos: Bool = false) async throws -> CallDevice {
        let device = try CallDevice("alice@example.com/mac")
        if twoVideos { device.accounts.devicesWithTwoVideos = try [#require(FullJID.parse("bob@example.com/phone"))] }
        await device.hear(.propose([.audio]), "call")
        try await device.connectCall("call")
        return device
    }

    var camera: ScriptedCamera? {
        engine.cameras.last
    }

    var screen: ScriptedScreen? {
        engine.screens.last
    }

    /// Has bob's phone take the video `name`, which this device added.
    func accept(_ name: String, category: String? = nil) async throws {
        let names = (0 ... (Int(name) ?? 0)).map(String.init)
        try await hearJingle(
            "content-accept", "call",
            JingleXML.bundle(names) + CallXML.video(name: name, creator: "responder", category: category, setup: "active")
        )
    }

    /// Turns the camera on, with a video for it if there is none.
    func turnCameraOn(in name: String? = "1") async throws {
        service.openCamera()
        camera?.emit(.running)
        await settle()
        service.showCamera()
        await settle()
        if let name { try await accept(name) }
        try #require(current?.camera?.use == .shown)
    }

    /// Shares a window from the click to the first frame.
    func captureScreen(replacingCamera: Bool = false) async throws {
        try service.shareScreen(replacingCamera: replacingCamera)
        screen?.emit(.chosen(.window), .running)
        await settle()
    }
}

@MainActor
struct CallServiceScreenTests {
    // MARK: - Beginning

    @Test func `nothing is offered before the first frame of what the user chose, and nothing shown before the other app took it`() async throws {
        let device = try await CallDevice.onCall()

        try device.service.shareScreen()
        await device.pass(.seconds(60))
        #expect(device.current?.screen?.use == .choosing)
        #expect(device.current?.screen?.isOn == false)
        #expect(device.current?.screen?.kind == nil)
        device.screen?.emit(.chosen(.display))
        await device.settle()
        #expect(device.current?.screen?.use == .starting)
        #expect(device.current?.screen?.kind == .display)
        #expect(device.sent.isEmpty)

        device.screen?.emit(.running)
        await device.settle()
        #expect(device.current?.screen?.use == .waiting)
        #expect(device.sent == ["content-add"])
        #expect(device.media?.sharedScreen == nil)
        try await device.accept("1")

        #expect(device.current?.screen?.use == .shown)
        #expect(device.media?.sharedScreen === device.screen?.picture)
        #expect(device.current?.media == [.audio])
    }

    @Test func `asking again while the picker is open takes the first question back`() async throws {
        let device = try await CallDevice.onCall()
        try device.service.shareScreen()
        let first = device.screen

        try device.service.shareScreen()
        first?.emit(.chosen(.window), .running)
        await device.settle()

        #expect(first?.isClosed == true)
        #expect(device.current?.screen?.use == .choosing)
        #expect(device.sent.isEmpty)
    }

    enum Obstacle: CaseIterable {
        case ringing, disconnected, newSession, noFeature
    }

    @Test(arguments: Obstacle.allCases)
    func `nobody is asked for a screen where none can be shown`(obstacle: Obstacle) async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), "call")
        if obstacle != .ringing { try await device.connectCall("call") }
        switch obstacle {
        case .ringing: break
        case .disconnected: await device.drop()
        case .newSession:
            await device.drop()
            try await device.beginSession(as: "again")
        case .noFeature: device.accounts.takesVideo = false
        }

        #expect(try !device.service.canShareScreen(in: #require(device.current)))
        try device.service.shareScreen()
        #expect(device.engine.screens.isEmpty)
    }

    // MARK: - Next to the Camera

    @Test(arguments: [true, false])
    func `with an app that shows two videos the camera stays as it is`(isPreview: Bool) async throws {
        let device = try await CallDevice.onCall(twoVideos: true)
        if isPreview { device.service.openCamera() } else { try await device.turnCameraOn() }
        let use = device.current?.camera?.use
        #expect(try !device.service.screenWouldReplaceCamera(in: #require(device.current)))

        try await device.captureScreen()
        try await device.accept(isPreview ? "1" : "2", category: "slides")

        #expect(device.current?.screen?.use == .shown)
        #expect(device.current?.screen?.replacesCamera == false)
        #expect(device.current?.camera?.use == use)
        #expect(device.camera?.isClosed == false)
        #expect(try device.service.canOpenCamera(in: #require(device.current)))
        device.service.stopSharing()
        #expect(device.media?.sharedScreen == nil)
        #expect(device.current?.camera?.use == use)
        #expect((device.media?.shownCamera != nil) == !isPreview)
    }

    @Test func `another device of the same person that shows two videos changes nothing`() async throws {
        let device = try await CallDevice.onCall()
        device.accounts.devicesWithTwoVideos = try [#require(FullJID.parse("bob@example.com/mac"))]
        try await device.turnCameraOn()

        #expect(try device.service.screenWouldReplaceCamera(in: #require(device.current)))
    }

    @Test func `a camera that is on is not replaced before the user agreed`() async throws {
        let device = try await CallDevice.onCall()
        try await device.turnCameraOn()

        #expect(try device.service.screenWouldReplaceCamera(in: #require(device.current)))
        #expect(throws: CallError.screenReplacesCamera) { try device.service.shareScreen() }
        #expect(device.engine.screens.isEmpty)

        try device.service.shareScreen(replacingCamera: true)
        #expect(device.engine.screens.count == 1)
        #expect(device.current?.camera?.use == .shown)
    }

    @Test func `with one video the camera makes way for the screen and is back the moment sharing stops`() async throws {
        let device = try await CallDevice.onCall()
        try await device.turnCameraOn()
        device.clearSent()

        try await device.captureScreen(replacingCamera: true)
        #expect(device.current?.screen?.use == .shown)
        #expect(device.current?.camera?.use == .replaced)
        #expect(device.current?.camera?.isOn == false)
        #expect(device.camera?.isClosed == false)
        #expect(device.media?.shownCamera == nil)

        device.service.stopSharing()

        #expect(device.screen?.isClosed == true)
        #expect(device.current?.screen == nil)
        #expect(device.media?.sharedScreen == nil)
        #expect(device.media?.shownCamera === device.camera?.picture)
        #expect(device.current?.camera?.use == .shown)
        await device.settle()
        #expect(device.sent.isEmpty)
    }

    @Test func `with one video no camera opens while a screen is chosen or shared`() async throws {
        let device = try await CallDevice.onCall()
        device.service.openCamera()
        let preview = device.camera

        try device.service.shareScreen()
        #expect(preview?.isClosed == true)
        #expect(device.current?.camera == nil)
        #expect(device.current?.screen?.replacesCamera == true)
        device.service.openCamera()
        #expect(device.engine.cameras.count == 1)
        device.screen?.emit(.chosen(.window), .running)
        await device.settle()
        try await device.accept("1")
        #expect(try !device.service.canOpenCamera(in: #require(device.current)))
        device.service.openCamera()
        #expect(device.engine.cameras.count == 1)

        device.service.stopSharing()
        await device.settle()
        #expect(device.media?.shownCamera == nil)
        #expect(device.sent.last == "mute")
        try await device.turnCameraOn(in: nil)
    }

    @Test(arguments: [true, false])
    func `a camera that goes off behind the screen does not come back`(isUnplugged: Bool) async throws {
        let device = try await CallDevice.onCall()
        try await device.turnCameraOn()
        try await device.captureScreen(replacingCamera: true)

        if isUnplugged { device.camera?.emit(.missing) } else { device.service.closeCamera() }
        await device.settle()

        #expect(device.current?.camera == nil)
        #expect(device.current?.cameraProblem == (isUnplugged ? .cameraMissing : nil))
        #expect(device.current?.screen?.use == .shown)
        device.service.stopSharing()
        await device.settle()
        #expect(device.media?.shownCamera == nil)
        #expect(device.sent.last == "mute")
    }

    @Test func `a camera that waits for the other app goes on waiting when sharing stops first`() async throws {
        let device = try await CallDevice.onCall()
        device.service.openCamera()
        device.camera?.emit(.running)
        await device.settle()
        device.service.showCamera()
        await device.settle()

        try await device.captureScreen(replacingCamera: true)
        #expect(device.current?.camera?.use == .replaced)
        #expect(device.sent == ["content-add"])
        device.service.stopSharing()
        #expect(device.current?.camera?.use == .waiting)

        try await device.accept("1")
        #expect(device.current?.camera?.use == .shown)
        #expect(device.media?.sharedScreen == nil)
    }

    // MARK: - Stopping

    enum Ending: CaseIterable {
        case hangUp, peer, offline, lostPath, replaced
    }

    @Test(arguments: Ending.allCases, [true, false])
    func `however a call ends, sharing ends in the same moment, also while the user chooses`(ending: Ending, isShown: Bool) async throws {
        let device = try await CallDevice.onCall()
        if isShown {
            try await device.captureScreen()
            try await device.accept("1")
        } else {
            try device.service.shareScreen()
        }
        let media = device.media
        device.clearSent()

        switch ending {
        case .hangUp: try device.service.hangUp(#require(device.current?.id))
        case .peer: try await device.hearJingle("session-terminate", "call")
        case .offline: device.service.purgeAccount(device.accountID)
        case .lostPath:
            await device.path(is: .disconnected)
            await device.pass(.seconds(31))
        case .replaced: await device.hear(.propose([.video]), "again")
        }

        #expect(device.screen?.isClosed == true)
        #expect(media?.sharedScreen == nil)
        device.screen?.emit(.chosen(.window), .running)
        await device.settle()
        #expect(device.current?.screen == nil)
        #expect(!device.sent.contains("content-add") && !device.sent.contains("mute"))
        #expect(device.engine.screens.count == 1)
    }

    @Test(arguments: [
        (CallScreenEnding.byUser, nil), (.contentGone, .contentGone), (.locked, .locked), (.bySystem, .endedBySystem),
        (.notAllowed, .notAllowed), (.failed, .notCaptured)
    ] as [(CallScreenEnding, CallScreenProblem?)])
    func `when the system ends sharing, the camera is back and the user learns what was not their doing`(ending: CallScreenEnding, problem: CallScreenProblem?) async throws {
        let device = try await CallDevice.onCall()
        try await device.turnCameraOn()
        try await device.captureScreen(replacingCamera: true)

        device.screen?.emit(.ended(ending))
        await device.settle()

        #expect(device.current?.screen == nil)
        #expect(device.current?.screenProblem == problem)
        #expect(device.media?.sharedScreen == nil)
        #expect(device.media?.shownCamera === device.camera?.picture)
        #expect(device.phase == .live)
        device.service.dismissScreenProblem()
        #expect(device.current?.screenProblem == nil)
    }

    @Test func `an app that takes no screen ends sharing and the user learns why`() async throws {
        let device = try await CallDevice.onCall(twoVideos: true)
        try await device.turnCameraOn()
        try await device.captureScreen()

        try await device.hearJingle("content-reject", "call", CallXML.reference("2", creator: "responder"))

        #expect(device.current?.screen == nil)
        #expect(device.current?.screenProblem == .refused(.notTaken))
        #expect(device.screen?.isClosed == true)
        #expect(device.current?.camera?.use == .shown)
        #expect(device.current?.cameraProblem == nil)
        try device.service.shareScreen()
        #expect(device.current?.screenProblem == nil)
    }

    // MARK: - The Peer

    @Test func `the peer's screen and camera are two pictures, and each ends by itself`() async throws {
        let device = try await CallDevice.onCall(twoVideos: true)
        try await device.hearJingle("content-add", "call", JingleXML.bundle("0", "1") + CallXML.video(category: "slides"))
        try await device.hearJingle("content-add", "call", JingleXML.bundle("0", "1", "2") + CallXML.video(name: "2", category: "speaker"))
        device.media?.receiveFrame(in: "1")
        await device.settle()
        #expect(device.current?.peerScreen != nil)
        #expect(device.current?.peerPicture == nil)
        #expect(device.current?.media == [.audio])
        device.media?.receiveFrame(in: "2")
        await device.settle()
        #expect(device.current?.peerPicture != nil)
        #expect(device.current?.media == [.audio, .video])

        try await device.hearJingle("session-info", "call", "<mute xmlns='urn:xmpp:jingle:apps:rtp:info:1' name='1' creator='initiator'/>")

        #expect(device.current?.peerScreen == nil)
        #expect(device.current?.peerPicture != nil)
    }
}
