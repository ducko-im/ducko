import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// The Dock and the menu bar show the status of the account the Contacts header shows.
@MainActor
struct IdentityStatusFaceTests {
    private let environment = AppEnvironment(
        store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore()
    )
    private let preferencesFixture = PreferencesFixture()
    private let preferences: StatusBarPreferences

    init() {
        self.preferences = StatusBarPreferences(defaults: preferencesFixture.defaults)
    }

    private var face: StatusFace {
        environment.identityStatusFace(preferences: preferences)
    }

    private func addConnectedAccount(_ jid: String) async throws -> UUID {
        let id = try await environment.accountService.createAccount(jidString: jid)
        environment.accountService.connectionStates[id] = try .connected(#require(FullJID.parse("\(jid)/ducko")))
        return id
    }

    @Test func `the face is closed eyes without an account`() {
        #expect(face == .offline)
    }

    @Test func `the duck sleeps while automatic Away applies, and shows Offline once the account disconnects`() async throws {
        let accountID = try await addConnectedAccount("alice@example.com")
        #expect(face == .available)

        await environment.presenceService.applyIdleTransition(idleTime: 400, timeout: 300)
        #expect(face == .idle)

        environment.accountService.connectionStates[accountID] = .disconnected
        #expect(face == .offline)
    }

    @Test func `an account with its own Away sleeps in the straw hat while automatic Away applies to another`() async throws {
        let otherID = try await addConnectedAccount("alice@example.com")
        let pickedID = try await addConnectedAccount("alice@other.example")
        await environment.presenceService.applyAccountPresence(.away, message: nil, accountID: pickedID, connect: { _ in }, disconnect: { _ in })
        await environment.presenceService.applyIdleTransition(idleTime: 400, timeout: 300)

        preferences.identityAccountID = pickedID
        #expect(face == .awayIdle)

        preferences.identityAccountID = otherID
        #expect(face == .idle)
    }
}
