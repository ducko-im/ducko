/// One account setting set to a new value, which the store writes without touching the account's other columns.
public enum AccountSettingChange: Sendable {
    case displayName(String?)
    case endpoint(host: String?, port: Int?)
    case resource(String?)
    case isEnabled(Bool)
    case connectOnLaunch(Bool)
    case requireTLS(Bool)
}
