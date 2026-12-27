import DuckoXMPP
import Foundation
import SystemConfiguration

public struct DefaultXMPPClientFactory: XMPPClientFactory {
    public init() {}

    public func makeClient(
        account: Account,
        secret: SignInSecret,
        resuming: StreamResumeContext?,
        requireTLSOverride: Bool?,
        services: ClientServices
    ) async -> (XMPPClient, StreamManagementModule) {
        var builder = XMPPClientBuilder(
            domain: account.jid.domainPart,
            username: account.jid.localPart ?? "",
            secret: secret
        )
        builder.withRequireTLS(requireTLSOverride ?? account.requireTLS)
        builder.withAllowsPLAIN(account.allowsPLAIN)
        builder.withPreferredResource(account.resource)
        builder.withUserAgent(SASL2UserAgent(device: SCDynamicStoreCopyComputerName(nil, nil) as String?))
        let rosterModule = RosterModule()
        let rosterVersion = account.rosterVersion
        rosterModule.setRosterVersionProvider { rosterVersion }
        let capsModule = CapsModule(resuming: resuming?.caps)
        let presenceModule = PresenceModule(capsModule: capsModule, resuming: resuming?.presence)
        let mucModule = MUCModule(resuming: resuming?.rooms, presenceModule: presenceModule)
        builder.withModule(ChatModule(mucModule: mucModule))
        builder.withModule(rosterModule)
        builder.withModule(presenceModule)
        builder.withModule(ServiceDiscoveryModule(resuming: resuming?.accountInfo))
        builder.withModule(capsModule)
        builder.withModule(mucModule)
        let pepModule = PEPModule()
        pepModule.registerNotifyInterest(XMPPNamespaces.bookmarks2)
        pepModule.registerNotifyInterest(XMPPNamespaces.displayedSynchronization)
        pepModule.registerNotifyInterest(XMPPNamespaces.avatarMetadata)
        pepModule.registerNotifyInterest(XMPPNamespaces.omemoDevices)
        pepModule.registerNotifyInterest(XMPPNamespaces.omemoLegacyDeviceList)
        builder.withModule(pepModule)
        let omemoModule: OMEMOModule = if let omemoService = services.omemo {
            await omemoService.buildModule(for: account.jid, accountID: account.id, pepModule: pepModule, mucModule: mucModule)
        } else {
            OMEMOModule(pepModule: pepModule, mucModule: mucModule)
        }
        builder.withModule(omemoModule)
        let standaloneModules: [any XMPPModule] = [
            VCardModule(), ReceiptsModule(), ChatStatesModule(), CarbonsModule(), MAMModule(), PingModule(), HTTPUploadModule(),
            BlockingModule(), StylingModule(), ChannelSearchModule(), RegistrationModule(), BitsOfBinaryModule(), OOBModule(),
            CSIModule()
        ]
        for module in standaloneModules + Self.jingleModules(callSessions: services.callSessions) {
            builder.withModule(module)
        }
        let sm = StreamManagementModule(previousState: resuming?.streamManagement)
        builder.withModule(sm)
        builder.withInterceptor(sm)
        return await (builder.build(), sm)
    }

    /// Only calls use the server's relays, so a client that takes none has no module that asks for them.
    private static func jingleModules(callSessions: JingleCallSessions?) -> [any XMPPModule] {
        let callModule = callSessions.map(JingleCallModule.init)
        let jingleModule = JingleModule(callModule: callModule, offersDirectCandidates: BuildEnvironment.jingleOffersDirectCandidates)
        guard let callModule else { return [jingleModule] }
        return [jingleModule, callModule, ExternalServicesModule()]
    }
}
