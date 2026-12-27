import DuckoTestSupport
import Testing
@testable import DuckoCore

@MainActor
struct CallPreferencesTests {
    @Test func `the chosen devices outlast the app, and so does the return to the system's choice`() {
        let fixture = PreferencesFixture()
        func launch() -> CallService {
            CallService(engine: nil, preferences: CallPreferences(defaults: fixture.defaults))
        }
        #expect(launch().microphoneID == nil)

        launch().chooseMicrophone("headset")
        launch().chooseSpeaker("display")
        launch().chooseCamera("phone")
        #expect(launch().microphoneID == "headset")
        #expect(launch().speakerID == "display")
        #expect(launch().cameraID == "phone")

        launch().chooseMicrophone(nil)
        #expect(launch().microphoneID == nil)
        #expect(launch().speakerID == "display")
    }
}
