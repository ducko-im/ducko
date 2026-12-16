import DuckoCore
import SwiftUI

/// What a device's pop-up in Device Fingerprints shows and offers: its trust, or resetting its session, which is an
/// action and never the pop-up's value.
enum DeviceTrustChoice: Hashable {
    case verified
    case trusted
    case notTrusted
    case resetSession

    /// The trust a device is treated as: an undecided device counts as trusted while Trust On First Use is on.
    init(_ level: OMEMOTrustLevel, trustOnFirstUse: Bool) {
        switch level.effective(trustOnFirstUse: trustOnFirstUse) {
        case .verified: self = .verified
        case .trusted: self = .trusted
        case .undecided, .untrusted: self = .notTrusted
        }
    }

    /// The trust states, in the order the pop-up lists them above Reset Session.
    static let trustStates: [DeviceTrustChoice] = [.verified, .trusted, .notTrusted]

    var title: LocalizedStringKey {
        switch self {
        case .verified: "Verified"
        case .trusted: "Trusted"
        case .notTrusted: "Not Trusted"
        case .resetSession: "Reset Session"
        }
    }

    var systemImage: String? {
        switch self {
        case .verified: "checkmark.seal.fill"
        case .trusted: "checkmark.circle"
        case .notTrusted: "exclamationmark.triangle"
        case .resetSession: nil
        }
    }

    /// Verifying compares a fingerprint, so it can't be chosen until the device's is known.
    func isDisabled(forFingerprint fingerprint: String) -> Bool {
        self == .verified && fingerprint.isEmpty
    }
}
