import Foundation

/// What sharing your status with an address does.
public enum ShareStatusDecision: Sendable, Equatable {
    case unknown
    case alreadyShared
    case approveRequest
    case alreadyPreApproved
    case preApprove
    case unavailable

    /// `contact` is the roster contact, nil when the address is not in the roster. `supportsPreApproval` is nil
    /// while the account is offline.
    public init(contact: Contact?, hasInboundRequest: Bool, supportsPreApproval: Bool?) {
        guard let supportsPreApproval else {
            self = .unknown
            return
        }
        switch contact?.subscription ?? Contact.Subscription.none {
        case .from, .both:
            self = .alreadyShared
        case .none, .to:
            if hasInboundRequest {
                self = .approveRequest
            } else if contact?.isPreApproved == true {
                self = .alreadyPreApproved
            } else {
                self = supportsPreApproval ? .preApprove : .unavailable
            }
        }
    }
}
