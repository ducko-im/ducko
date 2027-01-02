import DuckoTestSupport
import Foundation
@testable import DuckoCore
@testable import DuckoXMPP

/// A connected account on device 100 of `server`, which lists `peer`'s devices. The service handles no events.
@MainActor
struct PeerListing {
    nonisolated static let peer = BareJID(localPart: "peer", domainPart: "example.com")!

    let server: OMEMOServerFixture
    let service: OMEMOService
    /// Held here, since the service holds it weakly.
    let accounts: AccountService
    let accountID: UUID
    let connection: Task<Void, any Error>

    var store: MockOMEMOStore {
        server.store
    }

    /// The server lists `listing` as the peer's devices, or refuses to when it is nil, and `otherOwnDevices` next to
    /// device 100 as the account's.
    static func connect(
        listing: [UInt32]?, otherOwnDevices: [UInt32] = [], trustOnFirstUse: Bool = true
    ) async throws -> PeerListing {
        let server = try await OMEMOServerFixture(account: testJIDString, devices: [testJIDString: otherOwnDevices])
        try server.setDevices(listing, of: peer.description)
        let accounts = makeAccountService(
            store: MockPersistenceStore(), clientFactory: MockXMPPClientFactory(transport: server.transport, modules: server.modules)
        )
        let service = makeService(over: server.store, accounts: accounts, trustOnFirstUse: trustOnFirstUse)
        server.shareTrustGuard(of: service)
        let accountID = try await accounts.createAccount(jidString: testJIDString, requireTLS: false)
        let (_, connection) = try await driveMockConnect(accounts, accountID: accountID, transport: server.transport)
        return PeerListing(server: server, service: service, accounts: accounts, accountID: accountID, connection: connection)
    }

    /// The service another process runs over the same store, with a trust guard of its own.
    func otherProcess() -> OMEMOService {
        Self.makeService(over: store, accounts: accounts, trustOnFirstUse: false)
    }

    private static func makeService(over store: MockOMEMOStore, accounts: AccountService, trustOnFirstUse: Bool) -> OMEMOService {
        let service = OMEMOService(omemoStore: store, trustOnFirstUse: { trustOnFirstUse })
        service.setAccountService(accounts)
        return service
    }

    func disconnect() async {
        await accounts.disconnect(accountID: accountID)
        _ = await connection.result
    }
}
