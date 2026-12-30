import DuckoTestSupport
import DuckoXMPP
import Foundation
@testable import DuckoCore

@MainActor
extension ChatService {
    /// Keeps what arrives from `peer` from here on waiting until `release` is signaled, and then runs `operation` before it.
    func holdArrivals(
        from peer: BareJID, accountID: UUID, until release: AsyncSemaphore, _ operation: @escaping @MainActor () async throws -> Void = {}
    ) {
        _ = enqueueOperation(on: .arrivals(ArrivalPeer(accountID: accountID, jid: peer)), accountID: accountID) {
            await release.wait()
            try await operation()
        }
    }

    /// How many arrivals from `peer` are not taken up yet, the one being taken up included.
    func pendingArrivals(from peer: BareJID, accountID: UUID) -> Int {
        chatQueues[.arrivals(ArrivalPeer(accountID: accountID, jid: peer))]?.pending ?? 0
    }
}
