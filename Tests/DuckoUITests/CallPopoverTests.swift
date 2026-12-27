import AppKit
import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// A window the test puts on screen and takes off it as far as its content can tell.
private final class OccludedWindow: NSWindow {
    var isShown = false {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }

    override var occlusionState: NSWindow.OcclusionState {
        isShown ? .visible : []
    }
}

/// The popover of the call's item in the menu bar, on screen while a call runs.
@MainActor
private struct ShownPopover {
    let service: CallService
    let window: OccludedWindow
    let content: AccessibilityTree
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let environment: AppEnvironment
    private let video: CallVideoModel
    private let accounts = StrangerCallAccounts()

    init(callEngine: SilentCallEngine = SilentCallEngine(), _ change: (inout Call) -> Void = { _ in }) async throws {
        self.environment = try await ChatWindowFixture.make(callEngine: callEngine).environment
        self.service = environment.callService
        self.window = OccludedWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        service.accounts = accounts
        try Self.begin(in: service, change)
        self.video = CallVideoModel(environment: environment) { _, _ in AnyView(EmptyView()) }
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.isShown = true
        self.content = AccessibilityTree(of: window)
        show(CallPopover {})
    }

    /// Shows `view` in the place of what the window held.
    func show(_ view: some View) {
        host.rootView = AnyView(view.environment(environment).environment(video))
    }

    /// Has a new call run in place of whatever was there.
    func begin() throws {
        try Self.begin(in: service)
    }

    private static func begin(in service: CallService, _ change: (inout Call) -> Void = { _ in }) throws {
        let call = try makeCall(.live, change)
        service.calls = [call]
        service.line = CallLine(callID: call.id, media: SilentCallEngine().makeSession())
    }

    func end() {
        service.calls = []
        service.line = nil
    }
}

@MainActor
struct CallPopoverTests {
    /// The menu bar item's popover keeps its content, and so what it asked, from one opening to the next.
    @Test func `the question whether the screen replaces the camera is taken back when the popover closes`() async throws {
        let popover = try await ShownPopover { $0.camera = CallOwnCamera(use: .shown, state: .running, picture: ScriptedPicture()) }
        let content = popover.content
        defer { content.close() }

        try await eventually { content.press("call-share") }
        try await eventually { content.holds("call-share-confirm") }
        popover.window.isShown = false

        try await eventually { content.holds("call-share") }
        #expect(!content.holds("call-share-confirm"))
    }

    @Test func `a refused camera leads to System Settings, and none is turned on`() async throws {
        let popover = try await ShownPopover(callEngine: SilentCallEngine(allowsCamera: false))
        defer { popover.content.close() }

        try await eventually { popover.content.press("call-camera") }

        try await eventually { popover.content.holds("camera-preview-settings") }
        #expect(!popover.content.holds("camera-preview-confirm"))
        await leaveTimeForUnwantedWork()
        #expect(popover.service.current != nil && popover.service.current?.camera == nil)
    }

    @Test func `a double click on the camera button turns the camera on once`() async throws {
        let (question, answer) = (AsyncSemaphore(), AsyncSemaphore())
        let popover = try await ShownPopover(callEngine: SilentCallEngine {
            await question.signal()
            await answer.wait()
        })
        defer { popover.content.close() }
        try await eventually { popover.content.press("call-camera") }
        #expect(popover.content.press("call-camera"))
        await question.wait()
        await question.wait()

        await answer.signal()
        try await eventually { popover.service.current?.camera != nil }
        let camera = popover.service.line?.camera
        await answer.signal()
        await leaveTimeForUnwantedWork()

        #expect(camera != nil && popover.service.line?.camera === camera)
    }

    /// The view can stay when what it presents changes.
    @Test func `the camera goes off with a preview that took the place of another one`() async throws {
        let popover = try await ShownPopover()
        defer { popover.content.close() }
        for _ in 0 ..< 2 {
            popover.show(CameraPreview(request: CameraPreviewRequest(isAllowed: true)) {})
            await leaveTimeForUnwantedWork()
            try await eventually { popover.service.current?.camera != nil }
        }

        popover.window.isShown = false

        try await eventually { popover.service.current?.camera == nil }
    }

    @Test(arguments: [true, false])
    func `the next call gets no preview that was asked for in the one before`(beginsBeforeAnswer: Bool) async throws {
        let (question, answer) = (AsyncSemaphore(), AsyncSemaphore())
        let popover = try await ShownPopover(callEngine: SilentCallEngine {
            await question.signal()
            await answer.wait()
        })
        let content = popover.content
        defer { content.close() }
        try await eventually { content.press("call-camera") }
        await question.wait()

        popover.end()
        if beginsBeforeAnswer { try popover.begin() }
        await answer.signal()
        await leaveTimeForUnwantedWork()
        if !beginsBeforeAnswer { try popover.begin() }

        try await eventually { content.holds("call-camera") }
        await leaveTimeForUnwantedWork()
        #expect(!content.holds("camera-preview-cancel"))
        #expect(popover.service.current?.camera == nil)
    }
}
