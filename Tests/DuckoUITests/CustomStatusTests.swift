import DuckoCore
import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct CustomStatusTests {
    private let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
    private let fixture = PreferencesFixture()

    @Test func `a padded message is set and saved trimmed`() async throws {
        let preferences = StatusBarPreferences(defaults: fixture.defaults)

        environment.applyCustomStatus(.away, message: "  Lunch \n", saving: true, preferences: preferences)

        try await eventually { environment.presenceService.myPresence == .away }
        #expect(environment.presenceService.myStatusMessage == "Lunch")
        #expect(preferences.savedMessages(for: .away) == ["Lunch"])
    }

    @Test func `a whitespace-only message sets no message and saves nothing`() async throws {
        let preferences = StatusBarPreferences(defaults: fixture.defaults)

        environment.applyCustomStatus(.dnd, message: " \n ", saving: true, preferences: preferences)

        try await eventually { environment.presenceService.myPresence == .dnd }
        #expect(environment.presenceService.myStatusMessage == nil)
        #expect(preferences.savedMessages(for: .dnd).isEmpty)
    }

    @Test func `an unsaved message is set without joining the saved statuses`() async throws {
        let preferences = StatusBarPreferences(defaults: fixture.defaults)

        environment.applyCustomStatus(.away, message: "Errand", saving: false, preferences: preferences)

        try await eventually { environment.presenceService.myPresence == .away }
        #expect(environment.presenceService.myStatusMessage == "Errand")
        #expect(preferences.savedMessages(for: .away).isEmpty)
    }

    @Test func `the window starts from a request, else from the global status, and a started window keeps its own`() {
        // No account is connected, so the Contacts header shows Offline. Starting from Away proves the window reads the
        // global status, not the header.
        let presenceService = environment.presenceService
        presenceService.myPresence = .away
        presenceService.myStatusMessage = "Lunch"
        let request = CustomStatusPreset(presence: .dnd, message: "Focus")

        #expect(CustomStatusWindow.startingPreset(request: nil, hasStarted: false, presenceService: presenceService) == CustomStatusPreset(presence: .away, message: "Lunch"))
        #expect(CustomStatusWindow.startingPreset(request: nil, hasStarted: true, presenceService: presenceService) == nil)
        #expect(CustomStatusWindow.startingPreset(request: request, hasStarted: true, presenceService: presenceService) == request)
    }
}
