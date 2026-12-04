import Foundation

/// JSON-serializable mirror of `OMEMOModule.OMEMOIdentityData` used only by the
/// integration-test fixture flow. `OMEMOIdentityData` itself is not `Codable`
/// in production; this struct keeps the `Codable` dependency test-only.
///
/// Encoded as plain int-arrays (no base64) so fixture drift is visible to the
/// naked eye when inspecting the JSON.
struct FixtureOMEMOIdentity: Codable {
    let deviceID: UInt32
    /// Ed25519 seed (32 bytes).
    let identityKeyRaw: [UInt8]
    let signedPreKeyID: UInt32
    /// X25519 private key raw (32 bytes).
    let signedPreKeyRaw: [UInt8]
    /// Ed25519 signature over the signed pre-key (64 bytes).
    let signedPreKeySignature: [UInt8]
    let preKeys: [PreKey]
    struct PreKey: Codable {
        let keyID: UInt32
        /// X25519 private key raw (32 bytes).
        let keyRaw: [UInt8]
        /// Round-tripped so a prekey consumed in a prior run stays consumed on
        /// replay — re-advertising a used prekey can trip strict OMEMO peers.
        var isUsed: Bool = false
    }

    /// Shape invariants matching `OMEMOModule.OMEMOIdentityData` field docs.
    /// Guards against partial writes and byte-count drift from older fixture
    /// format revisions — a decoded-but-unusable fixture would otherwise be
    /// re-seeded each run and silently fail inside `handleConnect`.
    var passesShapeInvariants: Bool {
        !preKeys.isEmpty
            && identityKeyRaw.count == 32
            && signedPreKeyRaw.count == 32
            && signedPreKeySignature.count == 64
            && preKeys.allSatisfy { $0.keyRaw.count == 32 }
    }
}
