import DuckoTestSupport
import Testing
@testable import DuckoCore

@MainActor
struct OMEMOPreferencesTests {
    @Test
    func `new devices are not trusted on first use until the user turns it on`() {
        let fixture = PreferencesFixture()

        #expect(!OMEMOPreferences(defaults: fixture.defaults).trustOnFirstUse)
    }

    @Test(arguments: [true, false])
    func `the choice about trust on first use outlasts a relaunch`(isOn: Bool) {
        let fixture = PreferencesFixture()
        OMEMOPreferences(defaults: fixture.defaults).trustOnFirstUse = isOn

        #expect(OMEMOPreferences(defaults: fixture.defaults).trustOnFirstUse == isOn)
    }
}
