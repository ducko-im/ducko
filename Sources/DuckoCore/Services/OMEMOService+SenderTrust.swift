import DuckoXMPP
import Foundation

/// Whether the devices that sent messages are trusted for encryption, for the mark on their messages.
extension OMEMOService {
    /// Those of `devices` trusted for encryption now under the key each message was decrypted with. A device whose key
    /// could not be read is never among them, nor is one approved under another key, so a message through an old key gains
    /// nothing from a new one. Reads each owner's stored rows once, and needs no connection.
    func trustedSenders(among devices: Set<OMEMOSenderDevice>, accountID: UUID) async -> Set<OMEMOSenderDevice> {
        var trusted: Set<OMEMOSenderDevice> = []
        for (owner, devices) in Dictionary(grouping: devices, by: \.jid) {
            let devices = Array(devices)
            let trusts = await trust(inDevices: devices.map(\.deviceID), of: owner, accountID: accountID)
            let tofu = trustOnFirstUse()
            for (device, (_, trust)) in zip(devices, trusts)
                where trust.isApproved(trustOnFirstUse: tofu) && OMEMOFingerprint.matches(trust.fingerprint, device.fingerprint) {
                trusted.insert(device)
            }
        }
        return trusted
    }
}
