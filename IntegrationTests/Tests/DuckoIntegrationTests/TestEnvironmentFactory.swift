import DuckoCore
import DuckoData
import DuckoXMPP
import Foundation

/// Factory for fully isolated `AppEnvironment` instances backed by in-memory
/// SwiftData and a private temp directory for transcripts and credentials.
///
/// Mirrors `CLIBootstrap.setUp` and `DuckoApp.init` but swaps every persistent
/// store for a throw-away one so tests never touch developer data.
@MainActor
enum TestEnvironmentFactory {
    struct Environment {
        let environment: AppEnvironment
        let tempDirectory: URL
        let omemoStore: any OMEMOStore
    }

    /// Creates an isolated `AppEnvironment` plus the temp directory it owns.
    /// Callers are responsible for removing the temp directory in teardown.
    static func makeEnvironment(
        callEngine: (any CallMediaEngine)? = nil,
        onExternalEvent: (@Sendable (XMPPEvent, UUID) -> Void)? = nil
    ) throws -> Environment {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ducko-inttest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        do {
            let container = try ModelContainerFactory.makeContainer(inMemory: true)
            let store = SwiftDataPersistenceStore(modelContainer: container)
            let omemoStore = SwiftDataOMEMOStore(modelContainer: container)
            let transcripts = FileTranscriptStore(baseDirectory: tempDir.appendingPathComponent("Transcripts", isDirectory: true))
            let credentialStore = FileCredentialStore(fileURL: tempDir.appendingPathComponent("credentials.json"))

            let environment = AppEnvironment(
                store: store,
                transcripts: transcripts,
                credentialStore: credentialStore,
                omemoStore: omemoStore,
                downloadsDirectory: tempDir.appendingPathComponent("Downloads", isDirectory: true),
                callEngine: callEngine,
                onExternalEvent: onExternalEvent
            )

            return Environment(environment: environment, tempDirectory: tempDir, omemoStore: omemoStore)
        } catch {
            // Clean up the temp dir we just created — `withHarness` only owns the
            // teardown path once makeEnvironment returns successfully.
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }
}
