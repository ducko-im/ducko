/// What the server rejected when it refused a password sign-in.
public enum PasswordRejection: Sendable, Equatable {
    /// The password, or the address and password together, without saying which.
    case wrongPassword
    /// The address: the server has no such account.
    case unknownAccount
}
