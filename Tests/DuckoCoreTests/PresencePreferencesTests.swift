import DuckoTestSupport
import Testing
@testable import DuckoCore

@MainActor
struct PresencePreferencesTests {
    @Test
    func `contacts see when the user is idle until the user turns it off, which outlasts a relaunch`() {
        let fixture = PreferencesFixture()
        let preferences = PresencePreferences(defaults: fixture.defaults)
        #expect(preferences.sharesIdle)

        preferences.sharesIdle = false

        #expect(!PresencePreferences(defaults: fixture.defaults).sharesIdle)
    }
}
