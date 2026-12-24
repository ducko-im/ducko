import DuckoCore
import Foundation
import Testing

/// Waits until `service` counts the account as connected, failing the test when it doesn't within `arrivalTimeout`. A
/// sign-in can return before that, because the service handles the client's `.connected` event in a separate task.
@MainActor
public func awaitConnected(
    _ accountID: UUID, on service: AccountService, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    try await eventually(sourceLocation: sourceLocation) { service.connectedClient(for: accountID) != nil }
}
