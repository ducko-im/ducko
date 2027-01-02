/// Checking a device's sessions against the account's trust guard: a key exchange before its session is installed, and
/// a session before it is installed, decrypts or encrypts a message.
extension OMEMOModule {
    /// Wires the account's guard in place of the module's own, so pins and used pre-keys outlive this module. A
    /// disconnect leaves it in place, since a carbon can still be decrypted while the connection is torn down.
    package func configureTrustGuard(_ trustGuard: OMEMOTrustGuard) {
        state.withLock { $0.trustGuard = trustGuard }
    }

    /// What the guard compares a key exchange or a new session in `sessionKey`'s version with while it holds no key for
    /// the device: the device's session in that version, else its session in another version, since the device has one
    /// identity key in every version.
    static func existingSession(for sessionKey: SessionKey, in sessions: [SessionKey: OMEMOSession]) -> OMEMOTrustGuard.ExistingSession {
        let session = sessions[sessionKey] ?? OMEMOWireFormat.allCases.lazy.compactMap {
            sessions[SessionKey(jid: sessionKey.jid, deviceID: sessionKey.deviceID, version: $0)]
        }.first
        guard let session else { return .none }
        return session.peerFingerprint.map { .key($0) } ?? .unreadable
    }
}

/// Reading the key a device publishes, for the user to compare before anything is encrypted to the device.
package extension OMEMOModule {
    /// The stored fingerprint of the key `jid`'s device `deviceID` publishes, read from the bundle a send would build its
    /// session from, going by the device lists as last fetched or notified. Nil when that bundle is missing, may not
    /// be read, carries a signed pre-key signature that does not verify, or lists no pre-key, even if the device's bundle
    /// for the other version is usable. Throws when the fetch fails for a reason that can pass. Builds no session and pins
    /// no key.
    func publishedFingerprint(of jid: BareJID, deviceID: UInt32) async throws -> String? {
        let deviceLists = state.withLock { $0.deviceLists }
        let version = Self.receivingVersion(of: OMEMODeviceKey(jid: jid, deviceID: deviceID), in: deviceLists)
        do {
            let bundle = try await fetchBundle(from: jid, deviceID: deviceID, version: version)
            guard bundle.isSigned(format: version), !bundle.preKeys.isEmpty else { return nil }
            return omemoFingerprint(of: bundle.identityKey, format: version)
        } catch where Self.meansNoBundle(error) || Self.deniesAccess(error) {
            return nil
        }
    }

    /// Whether the server refused a fetch with `error` because this account may not read the bundle, so no session can be
    /// built with the device. Unlike `meansNoBundle`, this is no reason for a reset to discard a session that works.
    private static func deniesAccess(_ error: any Error) -> Bool {
        guard let condition = (error as? XMPPStanzaError)?.condition else { return false }
        return condition == .forbidden || condition == .notAuthorized || condition == .notAllowed
    }
}

extension OMEMOTrustGuard.Verdict {
    /// Throws the error that refuses the session, for any verdict but `accepted`.
    func check() throws {
        switch self {
        case .accepted: return
        case .untrusted: throw OMEMOModuleError.untrustedDevice
        case .keyMismatch: throw OMEMOModuleError.changedIdentityKey
        case .preKeyUsed: throw OMEMOModuleError.unknownPreKey
        }
    }
}
