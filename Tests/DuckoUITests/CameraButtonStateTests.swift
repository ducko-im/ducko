import DuckoTestSupport
import Testing
@testable import DuckoCore
@testable import DuckoUI

struct CameraButtonStateTests {
    private func camera(_ use: CallOwnCamera.Use, _ state: CallCameraState = .running) -> CallOwnCamera {
        var camera = CallOwnCamera(picture: ScriptedPicture())
        camera.use = use
        camera.state = state
        return camera
    }

    @Test(arguments: [
        (CallOwnCamera.Use.preview, "Turn Camera On"), (.waiting, "Turn Camera Off"), (.shown, "Turn Camera Off")
    ])
    func `the button shows the camera as on from when the user turned it on`(use: CallOwnCamera.Use, label: String) throws {
        let state = try CameraButtonState(makeCall(.live) { $0.camera = camera(use) }, canOpen: true, takesVideo: true)

        #expect(state.label == label)
    }

    @Test func `a camera that is on can be turned off when none could be turned on`() throws {
        let state = try CameraButtonState(makeCall(.live) { $0.camera = camera(.shown); $0.isDetached = true }, canOpen: false, takesVideo: true)

        #expect(state.isEnabled)
    }

    @Test func `a camera that cannot be turned on in a running call says why`() throws {
        let obstacle = { (takesVideo: Bool?, isDetached: Bool) in
            try CameraButtonState(makeCall(.live) { $0.isDetached = isDetached }, canOpen: false, takesVideo: takesVideo).obstacle
        }

        #expect(try obstacle(false, false) == "The other app can’t take video")
        #expect(try obstacle(nil, true) == "Ducko had to sign in again during this call, so no camera can be added")
        #expect(try obstacle(true, false) == "The camera can be turned on once Ducko is back online")
        #expect(try CameraButtonState(makeCall(.connecting), canOpen: false, takesVideo: nil).obstacle == nil)
    }

    @Test func `the button says that the screen replaces the camera, and that it comes back when it was on`() throws {
        let obstacle = { (camera: CallOwnCamera?) in
            try CameraButtonState(makeCall(.live) {
                $0.screen = .make(.shown, replacesCamera: true)
                $0.camera = camera
            }, canOpen: false, takesVideo: true).obstacle
        }

        #expect(try obstacle(nil)?.hasSuffix("Stop sharing to turn on the camera.") == true)
        #expect(try obstacle(camera(.replaced))?.hasSuffix("Your camera comes back when you stop sharing.") == true)
    }

    @Test func `a notice tells why the camera went off, and of one that is on and sends nothing`() throws {
        let notice = { (change: (inout Call) -> Void) in
            try CallNotice(makeCall(.live, change))
        }

        #expect(try notice { $0.cameraProblem = .cameraMissing } == .cameraOff(.cameraMissing))
        #expect(try notice { $0.camera = camera(.shown, .failed) } == .cameraNotResponding)
        #expect(try notice { $0.camera = camera(.preview, .failed) } == nil)
        #expect(try notice { $0.camera = camera(.shown) } == nil)
    }
}
