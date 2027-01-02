import DuckoCore
import SwiftUI

/// What a device's pop-up in Device Fingerprints shows and offers: its trust, or resetting its session, which is an
/// action and never the pop-up's value.
enum DeviceTrustChoice: Hashable {
    case verified
    case trusted
    case notTrusted
    /// The user has not decided about the device, which counts as trusted while Trust On First Use is on. The pop-up shows
    /// this and never offers it.
    case undecided(isTrustedOnFirstUse: Bool)
    case resetSession

    init(_ level: OMEMOTrustLevel, trustOnFirstUse: Bool) {
        switch level {
        case .verified: self = .verified
        case .trusted: self = .trusted
        case .untrusted: self = .notTrusted
        case .undecided: self = .undecided(isTrustedOnFirstUse: trustOnFirstUse)
        }
    }

    /// The trust states the pop-up of a device with `level` lists above Reset Session, in this order.
    static func choices(for level: OMEMOTrustLevel, trustOnFirstUse: Bool) -> [DeviceTrustChoice] {
        let current = DeviceTrustChoice(level, trustOnFirstUse: trustOnFirstUse)
        let decisions: [DeviceTrustChoice] = [.verified, .trusted, .notTrusted]
        return decisions.contains(current) ? decisions : [current] + decisions
    }

    var title: LocalizedStringKey {
        switch self {
        case .verified: "Verified"
        case .trusted: "Trusted"
        case .notTrusted: "Not Trusted"
        case let .undecided(isTrustedOnFirstUse): isTrustedOnFirstUse ? "Trusted on First Use" : "Not Decided"
        case .resetSession: "Reset Session"
        }
    }

    var systemImage: String? {
        switch self {
        case .verified: "checkmark.seal.fill"
        case .trusted: "checkmark.circle"
        case .notTrusted: "exclamationmark.triangle"
        case .undecided: "questionmark.circle"
        case .resetSession: nil
        }
    }

    /// A trust holds for a key, so none can be chosen until the device's fingerprint is known.
    func isDisabled(forFingerprint fingerprint: String) -> Bool {
        switch self {
        case .verified, .trusted: fingerprint.isEmpty
        case .undecided: true
        case .notTrusted, .resetSession: false
        }
    }
}
