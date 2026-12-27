import DuckoTestSupport
import Foundation
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

extension CallOwnScreen {
    static func make(_ use: Use, _ kind: CallScreenKind? = .display, replacesCamera: Bool = false) -> CallOwnScreen {
        CallOwnScreen(use: use, kind: kind, replacesCamera: replacesCamera, place: ScriptedScreen())
    }
}

/// The share button in a running call whose peer shows one video at a time.
@MainActor
struct ShareButtonTests {
    private let service: CallService
    private let model: CallVideoModel
    private let accounts = StrangerCallAccounts()

    init() async throws {
        let environment = try await ChatWindowFixture.make(callEngine: SilentCallEngine()).environment
        self.service = environment.callService
        self.model = CallVideoModel(environment: environment) { _, _ in AnyView(EmptyView()) }
        service.accounts = accounts
        let call = try makeCall(.live)
        service.calls = [call]
        service.line = CallLine(callID: call.id, media: SilentCallEngine().makeSession())
    }

    private var screen: CallOwnScreen? {
        service.current?.screen
    }

    private func setScreen(_ screen: CallOwnScreen?) {
        service.calls[0].screen = screen
        model.followCall()
    }

    @Test func `the button has the system ask what to share`() {
        #expect(model.pressShareButton() == .asking)
        #expect(screen?.use == .choosing)
    }

    @Test func `where nothing can be shared, the button asks for nothing`() {
        service.calls[0].isDetached = true

        #expect(model.pressShareButton() == .ignored)
        #expect(screen == nil)
    }

    @Test func `a click that stops sharing stops it at once, and a second one right after it begins nothing`() {
        setScreen(.make(.shown))

        #expect(model.pressShareButton() == .stopped)
        #expect(service.current?.screen == nil)

        #expect(model.pressShareButton() == .ignored)
        #expect(service.current?.screen == nil)
    }

    @Test func `a click just after sharing ended by itself begins nothing`() {
        setScreen(.make(.shown))
        setScreen(nil)

        #expect(model.pressShareButton() == .ignored)
        #expect(service.current?.screen == nil)
    }

    @Test func `the user closes the picker and can open it again right away`() {
        setScreen(.make(.choosing, nil))
        setScreen(nil)

        #expect(model.pressShareButton() == .asking)
        #expect(screen?.use == .choosing)
    }

    @Test func `nothing is asked of the system before the user agreed that the screen replaces their camera`() {
        service.calls[0].camera = CallOwnCamera(use: .shown, state: .running, picture: ScriptedPicture())

        #expect(model.pressShareButton() == .needsAgreement)
        #expect(service.current?.screen == nil)

        model.shareInPlaceOfCamera()
        #expect(screen?.replacesCamera == true)
    }
}

struct ScreenButtonStateTests {
    @Test func `the button can always stop what it began`() throws {
        let state = try ScreenButtonState(makeCall(.live) { $0.screen = .make(.shown) }, canShare: false, takesVideo: nil)

        #expect(state.isOn)
        #expect(state.isEnabled)
        #expect(state.label == "Stop Sharing")
    }

    @Test func `while the system asks what to share, the button says so and offers no stop`() throws {
        let state = try ScreenButtonState(makeCall(.live) { $0.screen = .make(.choosing, nil) }, canShare: true, takesVideo: nil)

        #expect(state.isChoosing)
        #expect(!state.isOn)
        #expect(state.label == "Share Screen")
    }

    @Test func `a running call tells why nothing can be shared, and one that is not running needs no reason`() throws {
        let obstacle = { (phase: Call.Phase, takesVideo: Bool?, isDetached: Bool) in
            try ScreenButtonState(makeCall(phase) { $0.isDetached = isDetached }, canShare: false, takesVideo: takesVideo).obstacle
        }

        #expect(try obstacle(.live, false, true) == "The other app can’t show a screen")
        #expect(try obstacle(.live, nil, true)?.contains("sign in again") == true)
        #expect(try obstacle(.live, nil, false)?.contains("back online") == true)
        #expect(try obstacle(.connecting, false, false) == nil)
    }
}

struct CallSharingTests {
    private func announcement(from old: CallSharing, _ change: (inout CallSharing) -> Void) -> String? {
        var new = old
        change(&new)
        return new.announcement(since: old, name: "Lena")
    }

    @Test func `it is told what the user shares, when that changes and when it ends`() throws {
        var sharing = try CallSharing(makeCall(.live))
        #expect(announcement(from: sharing) { $0.own = .display } == "You’re sharing your screen")

        sharing.own = .display
        #expect(announcement(from: sharing) { $0.own = .window } == "You’re sharing a window")
        #expect(announcement(from: sharing) { $0.own = nil } == "You stopped sharing")
        #expect(announcement(from: sharing) { $0.own = nil; $0.isEndExplained = true } == nil)
        #expect(announcement(from: sharing) { _ in } == nil)
    }

    @Test func `it is told when the peer begins and stops sharing`() throws {
        var sharing = try CallSharing(makeCall(.live))
        #expect(announcement(from: sharing) { $0.isPeerSharing = true } == "Lena is sharing a screen")

        sharing.isPeerSharing = true
        #expect(announcement(from: sharing) { $0.isPeerSharing = false } == "Lena stopped sharing")
    }
}
