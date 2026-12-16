import DuckoCore
import Foundation

extension DeviceFingerprintsSheet {
    /// What Reset All Sessions did with the contact's devices and with the account's other devices. `contact` is nil in
    /// a chat with the account's own address.
    struct ResetAllResult {
        let contact: Result<OMEMOSessionResetReport, any Error>?
        let own: Result<OMEMOSessionResetReport, any Error>

        /// A line for each half that failed, and for each device whose reset failed or whose key changed or was refused.
        /// A device the user marked untrusted, or one waiting to be trusted, shows that in its row, not as an error.
        func problems(peerName: String) -> [String] {
            let contactProblems = contact.map { Self.problems(in: $0, devices: "\(peerName)'s devices") } ?? []
            return contactProblems + Self.problems(in: own, devices: "Your other devices")
        }

        private static func problems(in result: Result<OMEMOSessionResetReport, any Error>, devices: String) -> [String] {
            switch result {
            case let .success(report):
                report.devices.filter { isProblem($0.outcome) }.map(\.summary)
            case let .failure(error):
                ["\(devices): \(error.localizedDescription)"]
            }
        }

        private static func isProblem(_ outcome: OMEMOSessionResetReport.Device.Outcome) -> Bool {
            switch outcome {
            case .failed, .keyChanged, .rebuiltKeyRefused: true
            case .rebuilt, .discarded, .noBundle, .notListed: false
            }
        }
    }

    /// Resets the sessions with the contact's devices, then with the account's other devices, also when the first
    /// reset fails. A chat with the account's own address resets them once.
    static func resetAllSessions(
        peerJID: String,
        ownJID: String,
        accountID: UUID,
        reset: (_ jid: String, _ accountID: UUID) async throws -> OMEMOSessionResetReport
    ) async -> ResetAllResult {
        var contact: Result<OMEMOSessionResetReport, any Error>?
        if !DeviceFingerprintsLayout.isSelfChat(peerJID: peerJID, ownJID: ownJID) {
            contact = await result { try await reset(peerJID, accountID) }
        }
        let own = await result { try await reset(ownJID, accountID) }
        return ResetAllResult(contact: contact, own: own)
    }

    private static func result(of reset: () async throws -> OMEMOSessionResetReport) async -> Result<OMEMOSessionResetReport, any Error> {
        do {
            return try await .success(reset())
        } catch {
            return .failure(error)
        }
    }
}
