import DuckoXMPP
import Foundation

/// The modules of an account's session, for work that cannot wait for the client.
extension AccountService {
    /// The room module of the client `client(for:)` returns, connected or not yet, readable without a suspension. A
    /// resumed stream's replayed stanzas are handled before the stream counts as connected. The module already holds
    /// what the resume carried, so it tells who sent them.
    func roomModule(for accountID: UUID) -> MUCModule? {
        connectionResources[accountID]?.muc
    }

    /// The room module of the client `connectedClient(for:)` returns, readable without a suspension.
    func connectedRoomModule(for accountID: UUID) -> MUCModule? {
        guard case .connected = connectionStates[accountID] else { return nil }
        return connectionResources[accountID]?.muc
    }

    /// The stream management module of the client `connectedClient(for:)` returns, readable without a suspension.
    func connectedStreamManagement(for accountID: UUID) -> StreamManagementModule? {
        guard case .connected = connectionStates[accountID] else { return nil }
        return connectionResources[accountID]?.streamManagement
    }

    /// The service discovery module of the client `client(for:)` returns, connected or not yet, as `roomModule(for:)`
    /// explains.
    func discoveryModule(for accountID: UUID) -> ServiceDiscoveryModule? {
        connectionResources[accountID]?.disco
    }

    /// The presence module of the client `client(for:)` returns, connected or not yet, as `roomModule(for:)` explains.
    func presenceModule(for accountID: UUID) -> PresenceModule? {
        connectionResources[accountID]?.presence
    }

    /// The entity capabilities module of the client `client(for:)` returns, connected or not yet, as `roomModule(for:)`
    /// explains.
    func capsModule(for accountID: UUID) -> CapsModule? {
        connectionResources[accountID]?.caps
    }

    /// The OMEMO module of the client `client(for:)` returns, connected or not yet, as `roomModule(for:)` explains.
    func omemoModule(for accountID: UUID) -> OMEMOModule? {
        connectionResources[accountID]?.omemo
    }
}
