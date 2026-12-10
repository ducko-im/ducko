import Foundation

/// What `RosterService.shareStatus` did. `preApprovalSent` means only that the pre-approval went out: the server
/// confirms it with a roster push that marks the contact pre-approved.
public enum ShareStatusResult: Sendable {
    case approved
    case preApprovalSent
    case alreadyShared
    case alreadyPreApproved
}
