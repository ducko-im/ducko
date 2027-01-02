import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Testing
@testable import DuckoCLI

/// A REPL session for `alice@example.com` that is not connected, so anything that needs the server fails.
@MainActor
func offlineREPLContext(
    formatter: any CLIFormatter, store: MockPersistenceStore = MockPersistenceStore(), omemoStore: (any OMEMOStore)? = nil,
    trustOnFirstUse: Bool = true
) async throws -> REPLContext {
    let environment = AppEnvironment(
        store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(), omemoStore: omemoStore,
        trustOnFirstUse: { trustOnFirstUse }
    )
    let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com", host: "example.com", port: 5222)
    return try REPLContext(formatter: formatter, environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("alice@example.com")))
}
