import DuckoCore

/// Who sees whose status with a roster contact, in plain words, and which of Contact Info's status actions apply.
struct StatusSharing {
    /// The Status row's value.
    let label: String
    /// The lines under the Status row, in the order they show. Each adds to what the value says, so there may be none.
    let lines: [String]
    let offersShareStatus: Bool
    let offersAskToSee: Bool

    /// `supportsPreApproval` is nil while it is unknown whether the server can share your status before the contact
    /// asks, as while the account is offline.
    init(contact: Contact, hasInboundRequest: Bool, supportsPreApproval: Bool?) {
        let name = contact.displayName
        let decision = ShareStatusDecision(contact: contact, hasInboundRequest: hasInboundRequest, supportsPreApproval: supportsPreApproval)
        self.label = switch contact.subscription {
        case .both: "Shared both ways"
        case .to: "Only you see theirs"
        case .from: "Only \(name) sees yours"
        case .none: "Not shared"
        }
        var lines: [String] = []
        if contact.isPendingSubscription {
            lines.append("Waiting for \(name) to answer.")
        }
        // A server may keep the pre-approval after the contact subscribed, when the line no longer applies.
        switch contact.subscription {
        case .none, .to:
            if contact.isPreApproved {
                lines.append("\(name) can see your status as soon as \(name) asks.")
            }
        case .from, .both:
            break
        }
        if decision == .unavailable {
            lines.append("If \(name) asks to see it, you can accept.")
        }
        self.lines = lines

        switch decision {
        case .approveRequest, .preApprove:
            self.offersShareStatus = true
        case .unknown, .alreadyShared, .alreadyPreApproved, .unavailable:
            self.offersShareStatus = false
        }
        switch contact.subscription {
        case .none, .from:
            self.offersAskToSee = !contact.isPendingSubscription
        case .to, .both:
            self.offersAskToSee = false
        }
    }
}
