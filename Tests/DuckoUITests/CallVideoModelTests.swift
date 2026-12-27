import DuckoTestSupport
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// A running call, whose camera a test opens and whose peer it lets show a picture.
@MainActor
private struct VideoCall {
    let service: CallService
    let model: CallVideoModel
    private let accounts = StrangerCallAccounts()

    init() async throws {
        let environment = try await ChatWindowFixture.make(callEngine: SilentCallEngine()).environment
        self.service = environment.callService
        self.model = CallVideoModel(environment: environment) { _, _ in AnyView(EmptyView()) }
        service.accounts = accounts
        try begin()
    }

    func begin() throws {
        let call = try makeCall(.live)
        service.calls = [call]
        service.line = CallLine(callID: call.id, media: SilentCallEngine().makeSession())
    }

    var camera: CallOwnCamera? {
        service.current?.camera
    }

    func peerShows(_ picture: (any CallPicture)?) {
        service.calls[0].peerPicture = picture
        model.followCall()
    }

    func peerShares(_ picture: (any CallPicture)?) {
        service.calls[0].peerScreen = picture
        model.followCall()
    }

    func openPreview(_ id: UUID) throws {
        model.previewAppeared(id)
        try #require(camera != nil)
    }
}

@MainActor
struct CameraPreviewTests {
    @Test func `the camera is on for as long as its preview is on screen`() async throws {
        let call = try await VideoCall()
        let preview = UUID()

        try call.openPreview(preview)
        #expect(call.camera?.isOn == false)

        call.model.previewDisappeared(preview)
        #expect(call.camera == nil)
    }

    @Test(arguments: [true, false])
    func `a preview keeps the camera when the one before it goes, in either order`(isNewFirst: Bool) async throws {
        let call = try await VideoCall()
        let (old, new) = (UUID(), UUID())
        try call.openPreview(old)

        if isNewFirst {
            call.model.previewAppeared(new)
            call.model.previewDisappeared(old)
        } else {
            call.model.previewDisappeared(old)
            call.model.previewAppeared(new)
        }

        #expect(call.camera != nil)
        call.model.previewDisappeared(new)
        #expect(call.camera == nil)
    }

    @Test func `a preview that learns late that it left the screen does not close the next one`() {
        let (old, new) = (CameraPreviewRequest(isAllowed: true), CameraPreviewRequest(isAllowed: true))
        var shown: CameraPreviewRequest? = new
        let binding = Binding(get: { shown }, set: { shown = $0 })

        binding.end(old)
        #expect(shown?.id == new.id)
        binding.end(new)
        #expect(shown == nil)
    }

    @Test func `the camera stays on when its preview closes because the user turned it on`() async throws {
        let call = try await VideoCall()
        let preview = UUID()
        try call.openPreview(preview)
        call.service.calls[0].camera?.state = .running

        call.service.showCamera()
        call.model.previewDisappeared(preview)

        #expect(call.camera?.isOn == true)
    }
}

@MainActor
struct CallWindowOpeningTests {
    /// What the app was asked to do with the window, in order.
    private enum Step {
        case openedQuietly
        case openedInFront
        case closed
    }

    private final class Log {
        var steps: [Step] = []
    }

    private func call() async throws -> (VideoCall, Log) {
        let (call, log) = try await (VideoCall(), Log())
        call.model.openWindow = { log.steps.append($0 ? .openedInFront : .openedQuietly) }
        call.model.closeWindow = { log.steps.append(.closed) }
        return (call, log)
    }

    @Test func `the window opens without interrupting for the peer's picture and closes with it`() async throws {
        let (call, log) = try await call()

        call.model.followCall()
        #expect(log.steps.isEmpty)
        call.peerShows(ScriptedPicture())
        call.model.followCall()
        call.peerShows(nil)
        call.peerShows(ScriptedPicture())

        #expect(log.steps == [.openedQuietly, .closed, .openedQuietly])
    }

    @Test func `the peer's screen alone opens the window, which stays for as long as either picture is there`() async throws {
        let (call, log) = try await call()

        call.peerShares(ScriptedPicture())
        #expect(log.steps == [.openedQuietly])

        call.peerShows(ScriptedPicture())
        call.peerShares(nil)
        call.peerShares(ScriptedPicture())
        call.peerShows(nil)
        #expect(log.steps == [.openedQuietly])

        call.peerShares(nil)
        #expect(log.steps == [.openedQuietly, .closed])
    }

    @Test func `the window waits for the user to finish with their camera's preview`() async throws {
        let (call, log) = try await call()
        let preview = UUID()
        try call.openPreview(preview)

        call.peerShows(ScriptedPicture())
        #expect(log.steps.isEmpty)

        call.model.previewDisappeared(preview)
        #expect(log.steps == [.openedQuietly])
    }

    @Test func `a window the user closed stays closed for the call until they ask for it`() async throws {
        let (call, log) = try await call()
        call.peerShows(ScriptedPicture())

        call.model.windowClosed()
        call.peerShows(nil)
        call.peerShows(ScriptedPicture())
        #expect(log.steps == [.openedQuietly])

        call.model.showWindow()
        #expect(log.steps == [.openedQuietly, .openedInFront])

        call.model.windowClosed()
        try call.begin()
        call.peerShows(ScriptedPicture())
        #expect(log.steps == [.openedQuietly, .openedInFront, .openedQuietly])
    }

    @Test func `the user brings an open window to the front, and nothing while the peer shows nothing`() async throws {
        let (call, log) = try await call()
        call.model.showWindow()
        #expect(log.steps.isEmpty)

        call.peerShows(ScriptedPicture())
        call.model.showWindow()
        #expect(log.steps == [.openedQuietly, .openedInFront])
    }
}
