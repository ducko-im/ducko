import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private extension CallDevice {
    /// A device in a call with bob's phone.
    static func onCall(_ callID: String = "call") async throws -> CallDevice {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), callID)
        try await device.connectCall(callID)
        return device
    }

    var camera: ScriptedCamera? {
        engine.cameras.last
    }

    /// Opens the preview and has its camera run.
    func previewCamera() async throws {
        service.openCamera()
        camera?.emit(.running)
        await settle()
        try #require(current?.camera?.use == .preview)
    }

    /// Turns the camera on, and has bob's phone take its picture.
    func turnCameraOn() async throws {
        try await previewCamera()
        service.showCamera()
        await settle()
        try await hearJingle("content-accept", "call", JingleXML.bundle("0", "1") + CallXML.video(creator: "responder", setup: "active"))
        try #require(current?.camera?.use == .shown)
    }
}

@MainActor
struct CallServiceCameraTests {
    // MARK: - Turning It On

    @Test func `the preview is for the user alone, and only turning the camera on lets the peer see it`() async throws {
        let device = try await CallDevice.onCall()

        try await device.previewCamera()
        await device.pass(.seconds(60))
        #expect(device.sent.isEmpty)
        #expect(device.media?.shownCamera == nil)
        #expect(device.current?.camera?.devices?.cameras == ScriptedCamera.devices)

        device.service.showCamera()
        await device.settle()
        #expect(device.sent == ["content-add"])
        #expect(device.current?.camera?.use == .waiting)
        #expect(device.current?.media == [.audio])
        #expect(device.media?.shownCamera == nil)

        try await device.hearJingle("content-accept", "call", JingleXML.bundle("0", "1") + CallXML.video(creator: "responder", setup: "active"))
        #expect(device.current?.camera?.use == .shown)
        #expect(device.media?.shownCamera === device.camera?.picture)
        #expect(device.current?.media == [.audio, .video])
        #expect(device.changes.filter { $0 == .becameVideo }.count == 1)
    }

    @Test(arguments: [CallCameraState.starting, .failed, .missing])
    func `a preview without a picture cannot be turned on`(state: CallCameraState) async throws {
        let device = try await CallDevice.onCall()
        device.service.openCamera()
        device.camera?.emit(state)
        await device.settle()

        device.service.showCamera()

        await device.settle()
        #expect(device.sent.isEmpty)
        #expect(device.current?.camera?.use == .preview)
        #expect(device.current?.camera?.state == state)
    }

    enum Obstacle: CaseIterable {
        case ringing, disconnected, newSession, noFeature
    }

    @Test(arguments: Obstacle.allCases)
    func `no camera opens where none can be shown`(obstacle: Obstacle) async throws {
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

        #expect(try !device.service.canOpenCamera(in: #require(device.current)))
        device.service.openCamera()
        #expect(device.engine.cameras.isEmpty)
    }

    // MARK: - Turning It Off

    @Test(arguments: [true, false])
    func `closing turns the camera off, and turning it on again needs a preview`(isShown: Bool) async throws {
        let device = try await CallDevice.onCall()
        if isShown { try await device.turnCameraOn() } else { try await device.previewCamera() }
        let first = device.camera
        device.clearSent()

        device.service.closeCamera()

        #expect(first?.isClosed == true)
        #expect(device.media?.shownCamera == nil)
        #expect(device.current?.camera == nil)
        await device.settle()
        #expect(device.sent == (isShown ? ["mute"] : []))
        device.service.showCamera()
        await device.settle()
        #expect(device.media?.shownCamera == nil)
        try await device.previewCamera()
        #expect(device.camera !== first)
        #expect(device.media?.shownCamera == nil)
    }

    enum Ending: CaseIterable {
        case hangUp, peer, offline, lostPath, replaced
    }

    @Test(arguments: Ending.allCases, [true, false])
    func `however a call ends, its camera is off in the same moment`(ending: Ending, isShown: Bool) async throws {
        let device = try await CallDevice.onCall()
        if isShown { try await device.turnCameraOn() } else { try await device.previewCamera() }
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

        #expect(device.camera?.isClosed == true)
        #expect(device.engine.sessions.first?.isClosed == true)
        await device.settle()
        #expect(!device.sent.contains("mute"))
        #expect(device.engine.cameras.count == 1)
    }

    @Test func `a camera that is disconnected goes off, and in the preview another can be chosen`() async throws {
        let device = try await CallDevice.onCall()
        try await device.previewCamera()
        device.camera?.emit(.missing)
        await device.settle()
        #expect(device.current?.camera?.state == .missing)
        device.service.closeCamera()
        try await device.turnCameraOn()

        device.camera?.emit(.missing)
        await device.settle()

        #expect(device.current?.camera == nil)
        #expect(device.current?.cameraProblem == .cameraMissing)
        #expect(device.camera?.isClosed == true)
        #expect(device.media?.shownCamera == nil)
        #expect(device.sent.last == "mute")
    }

    @Test func `the chosen camera is used at once and remembered`() async throws {
        let device = try await CallDevice.onCall()
        try await device.turnCameraOn()
        let first = device.camera

        device.service.chooseCamera("second")
        await device.settle()

        #expect(first?.id == "second")
        #expect(device.current?.camera?.devices?.camera?.id == "second")
        #expect(device.current?.camera?.use == .shown)
        device.service.closeCamera()
        try await device.previewCamera()
        #expect(device.camera?.id == "second")
        #expect(device.service.cameraID == "second")
    }

    @Test func `another camera chosen in the preview is shown once its own picture runs`() async throws {
        let device = try await CallDevice.onCall()
        try await device.previewCamera()

        device.service.chooseCamera("second")
        await device.settle()
        device.service.showCamera()
        #expect(device.current?.camera?.use == .preview)
        device.camera?.emit(.running)
        await device.settle()
        device.service.showCamera()

        #expect(device.current?.camera?.use == .waiting)
    }

    // MARK: - What the Other App Does

    @Test func `an app that takes no video ends the camera and the user learns why`() async throws {
        let device = try await CallDevice.onCall()
        try await device.previewCamera()
        device.service.showCamera()
        await device.settle()

        try await device.hearJingle("content-reject", "call", CallXML.reference("1", creator: "responder"))

        #expect(device.current?.camera == nil)
        #expect(device.current?.cameraProblem == .refused(.notTaken))
        #expect(device.camera?.isClosed == true)
        #expect(device.current?.media == [.audio])
        #expect(device.phase == .live)
        try await device.previewCamera()
        #expect(device.current?.cameraProblem == nil)
    }

    @Test(arguments: [true, false])
    func `a new session ends a camera the other app has not taken, and leaves one it sees`(isShown: Bool) async throws {
        let device = try await CallDevice.onCall()
        if isShown {
            try await device.turnCameraOn()
        } else {
            try await device.previewCamera()
            device.service.showCamera()
            await device.settle()
        }

        await device.drop()
        try await device.beginSession(as: "again")

        #expect(device.camera?.isClosed == !isShown)
        #expect(device.current?.cameraProblem == (isShown ? nil : .refused(.signallingLost)))
        #expect(device.phase == .live)
        device.service.closeCamera()
        #expect(device.media?.shownCamera == nil)
    }

    @Test func `accepting a video call shows the caller's picture and leaves the own camera off`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio, .video]), "call")
        try await device.acceptCurrent()
        try await device.hearJingle("session-initiate", "call", JingleXML.bundle("0", "1") + CallXML.audio() + CallXML.video())
        await device.path(is: .connected)
        #expect(device.current?.peerPicture == nil)

        device.media?.receiveFrame()
        await device.settle()

        #expect(device.current?.peerPicture != nil)
        #expect(device.engine.cameras.isEmpty)
        #expect(device.current?.camera == nil)
        #expect(!device.changes.contains(.becameVideo))
        try await device.hearJingle("session-info", "call", "<mute xmlns='urn:xmpp:jingle:apps:rtp:info:1' name='1' creator='initiator'/>")
        #expect(device.current?.peerPicture == nil)
    }

    @Test func `the other side's camera makes an audio call a video call from its first picture on`() async throws {
        let device = try await CallDevice.onCall()

        try await device.hearJingle("content-add", "call", JingleXML.bundle("0", "1") + CallXML.video())
        #expect(device.current?.media == [.audio])
        #expect(try device.service.takesVideo(#require(device.current)) == true)
        device.media?.receiveFrame()
        await device.settle()

        #expect(device.current?.media == [.audio, .video])
        #expect(device.changes.last == .becameVideo)
    }
}
