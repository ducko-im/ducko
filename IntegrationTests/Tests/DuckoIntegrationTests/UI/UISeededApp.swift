import Foundation

/// Shared launch helper for UI integration tests that need a pre-seeded
/// account before `DuckoApp` boots into its contact list.
///
/// Why direct `CLIProcess` instead of `CLIProcess.withProcess`: the scoped
/// helper invokes `CLIProcess.cleanupProfileDirectory()` in its teardown,
/// which would wipe the seeded credentials at
/// `~/Library/Application Support/Ducko-Dev-<profile>/` before `DuckoApp`
/// launches. We instantiate `CLIProcess` directly so the seed survives, and
/// `AppAccessor`'s own `.postExit` cleanup queue reaps the shared profile
/// directory at the end via `CLIProcess.removeProfileDirectory(profile:)`.
@MainActor
enum UISeededApp {
    /// Seeds Alice's account into a fresh `DUCKO_PROFILE`, then an offline
    /// account for each of `offlineJIDs` after it, and runs `body` against an
    /// `AppAccessor` launched into the contact list. The offline accounts
    /// point at a closed loopback port and do not connect on launch.
    ///
    /// Naming mirrors `with…` siblings (`CLIProcess.withProcess`,
    /// `AppAccessor.withAppAccessor`, `TestHarness.withHarness`).
    static func withSeededApp<T: Sendable>(
        alsoSeeding offlineJIDs: [String] = [],
        _ body: sending (AppAccessor) async throws -> T
    ) async throws -> T {
        let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
        let cli = CLIProcess(profile: profile)
        do {
            try await cli.seedAccount(TestCredentials.alice)
            for jid in offlineJIDs {
                try await cli.seedUnreachableAccount(jid: jid, host: "127.0.0.1", port: CLIProcess.reserveClosedLoopbackPort())
            }
        } catch {
            // Seed may have created a partial profile dir before failing —
            // reap it explicitly because `AppAccessor.withAppAccessor` (and
            // its post-exit cleanup) is not entered when seeding throws.
            await CLIProcess.removeProfileDirectory(profile: profile)
            throw error
        }

        return try await AppAccessor.withAppAccessor(profile: profile, target: .contactList) { app in
            try await body(app)
        }
    }

    /// Seeds each of `credentials` into a fresh `DUCKO_PROFILE` of its own and runs `body` against an app for each, side by
    /// side, whose calls need no microphone. Two apps of one account are two of that user's devices. With a `port` the
    /// accounts sign in there on their domain instead of resolving that.
    static func withCallApps<T: Sendable>(
        _ credentials: [TestCredentials.Credential], port: UInt16? = nil, _ body: sending ([AppAccessor]) async throws -> T
    ) async throws -> T {
        let profiles = credentials.map { "inttest-ui-\($0.label)-\(UUID().uuidString.prefix(8))" }
        do {
            for (profile, credential) in zip(profiles, credentials) {
                try await CLIProcess(profile: profile).seedAccount(credential, port: port)
            }
            return try await AppAccessor.withCallApps(profiles: profiles) { apps in
                try await body(apps)
            }
        } catch {
            // An app removes its profile when it quits, but one that never launched does not.
            for profile in profiles {
                await CLIProcess.removeProfileDirectory(profile: profile)
            }
            throw error
        }
    }
}
