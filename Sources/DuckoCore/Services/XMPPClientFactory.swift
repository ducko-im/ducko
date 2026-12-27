import DuckoXMPP

/// What the client of a reconnect takes over from the one whose stream it tries to resume.
public struct StreamResumeContext: Sendable {
    public var streamManagement: SMResumeState
    public let rooms: MUCResumeState?
    public let accountInfo: ServiceDiscoveryModule.InfoResult?
    public let presence: PresenceResumeState?
    public let caps: CapsResumeState?

    public init(
        streamManagement: SMResumeState, rooms: MUCResumeState?, accountInfo: ServiceDiscoveryModule.InfoResult?, presence: PresenceResumeState?,
        caps: CapsResumeState?
    ) {
        self.streamManagement = streamManagement
        self.rooms = rooms
        self.accountInfo = accountInfo
        self.presence = presence
        self.caps = caps
    }
}

/// What the modules of an account's client work with that outlives the client.
public struct ClientServices: Sendable {
    public let omemo: OMEMOService?
    /// Without any, the client neither takes calls nor advertises them.
    public let callSessions: JingleCallSessions?

    public init(omemo: OMEMOService? = nil, callSessions: JingleCallSessions? = nil) {
        self.omemo = omemo
        self.callSessions = callSessions
    }
}

public protocol XMPPClientFactory: Sendable {
    func makeClient(
        account: Account,
        secret: SignInSecret,
        resuming: StreamResumeContext?,
        requireTLSOverride: Bool?,
        services: ClientServices
    ) async -> (XMPPClient, StreamManagementModule)
}
