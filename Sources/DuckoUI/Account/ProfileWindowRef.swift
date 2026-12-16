import Foundation

/// Presentation value for the My Profile window. Each account has its own profile, so the window carries the account
/// it edits, and opening My Profile for an account whose window is open raises that window.
public struct ProfileWindowRef: Codable, Hashable {
    public var accountID: UUID

    public init(accountID: UUID) {
        self.accountID = accountID
    }
}
