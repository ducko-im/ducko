import DuckoXMPP

/// A device that sent an encrypted message, under the key the message was decrypted with.
public struct OMEMOSenderDevice: Codable, Hashable, Sendable {
    public let jid: BareJID
    public let deviceID: UInt32
    /// The stored fingerprint of that key. Empty when it could not be read, which matches no key.
    public let fingerprint: String

    public init(jid: BareJID, deviceID: UInt32, fingerprint: String) {
        self.jid = jid
        self.deviceID = deviceID
        self.fingerprint = fingerprint
    }
}
