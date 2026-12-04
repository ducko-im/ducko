import DuckoXMPP
import Foundation

public struct Account: Sendable, Identifiable {
    public var id: UUID
    public var jid: BareJID
    public var displayName: String?
    public var isEnabled: Bool
    public var connectOnLaunch: Bool
    public var host: String?
    public var port: Int?
    public var resource: String?
    public var requireTLS: Bool
    public var rosterVersion: String?
    public var certificateFingerprint: String?
    /// Whether a server offering only PLAIN gets the password. Off by default; a verified SCRAM sign-in turns it off.
    public var allowsPLAIN: Bool
    /// Set when the account is created and changed only by switching it to browser sign-in. Saving the account keeps the
    /// stored method, so a stale copy cannot undo a switch.
    public var signInMethod: SignInMethod
    public var importedFrom: String?
    public var createdAt: Date

    public init(
        id: UUID,
        jid: BareJID,
        displayName: String? = nil,
        isEnabled: Bool,
        connectOnLaunch: Bool,
        host: String? = nil,
        port: Int? = nil,
        resource: String? = nil,
        requireTLS: Bool = true,
        rosterVersion: String? = nil,
        certificateFingerprint: String? = nil,
        allowsPLAIN: Bool = false,
        signInMethod: SignInMethod = .password,
        importedFrom: String? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.jid = jid
        self.displayName = displayName
        self.isEnabled = isEnabled
        self.connectOnLaunch = connectOnLaunch
        self.host = host
        self.port = port
        self.resource = resource
        self.requireTLS = requireTLS
        self.rosterVersion = rosterVersion
        self.certificateFingerprint = certificateFingerprint
        self.allowsPLAIN = allowsPLAIN
        self.signInMethod = signInMethod
        self.importedFrom = importedFrom
        self.createdAt = createdAt
    }

    /// Non-empty title: the set name, else the full JID when no name is set or the name is blank.
    public var displayTitle: String {
        guard let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return jid.description }
        return displayName
    }
}

public typealias TLSInfo = DuckoXMPP.TLSInfo
