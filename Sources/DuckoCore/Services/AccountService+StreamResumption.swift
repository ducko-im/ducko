import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.account")

extension AccountService {
    /// Signs in to resume `resuming` at the location its server prefers, when it named one that can be read. When
    /// reconnecting there fails for any reason but one that ends the sign-in, the same attempt signs in through the
    /// account's usual endpoint, still resuming the stream when it can be (XEP-0198 §3).
    func signInResuming(account: Account, attemptID: UUID, secret: ResolvedSecret, resuming: StreamResumeContext?) async throws {
        func signInAsUsual(resuming: StreamResumeContext?) async throws {
            try await signInAttempt(account: account, attemptID: attemptID, secret: secret, resuming: resuming) { client in
                try await client.connect(to: account)
            }
        }

        guard let location = resuming?.streamManagement.locationEndpoint else {
            try await signInAsUsual(resuming: resuming)
            return
        }
        let port = location.port ?? 5222
        do {
            try await signInAttempt(account: account, attemptID: attemptID, secret: secret, resuming: resuming) { client in
                try await client.connect(host: location.host, port: port)
            }
        } catch where !Self.endsSignIn(error) && connectionResources[account.id]?.attemptID == attemptID {
            log.info("Reconnecting at the server's preferred location failed, so the account connects as usual")
            log.debug("Reconnecting at \(location.host):\(port) failed with: \(error)")
            onRosterSessionEnded?(account.id, attemptID)
            // Read again rather than reusing `resuming`: the failed attempt may have used up the resumable state.
            var fallback = Self.resumeContext(of: connectionResources[account.id])
            fallback?.streamManagement.location = nil
            try await signInAsUsual(resuming: fallback)
        }
    }

    /// Whether `error` ends the sign-in wherever it connects: a cancellation, a failed browser sign-in, or credentials
    /// the server refused.
    private static func endsSignIn(_ error: any Error) -> Bool {
        Task.isCancelled || error is CancellationError || error is SSOError || isCredentialsRejected(error)
    }
}
