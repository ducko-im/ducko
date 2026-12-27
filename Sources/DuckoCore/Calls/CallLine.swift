import DuckoXMPP
import Foundation

/// The media of the one call that rings or runs here, from when it is prepared until the call ends.
@MainActor
final class CallLine {
    /// The local id of the call it belongs to.
    let callID: UUID
    let media: any CallMediaSession
    /// The relays asked for while the call rings, to have them once the user accepts.
    var relays: Task<CallRelays?, Never>?
    /// Set once it is decided which way the peer may be reached.
    var access: CallAccess?
    var negotiation: CallNegotiation?
    var eventTask: Task<Void, Never>?
    /// The camera that is on, for the user alone or for the peer too.
    private(set) var camera: (any CallCamera)?
    private var cameraTask: Task<Void, Never>?
    /// The screen the user shares, or is asked to choose.
    private(set) var screen: (any CallScreen)?
    private var screenTask: Task<Void, Never>?
    /// Whether ICE was restarted since the path last broke.
    var hasRestarted = false

    init(callID: UUID, media: any CallMediaSession) {
        self.callID = callID
        self.media = media
    }

    /// Takes `camera` in the place of the one before, with the one reader of its events.
    func open(_ camera: any CallCamera, onEvent: @escaping @MainActor (CallCameraEvent) -> Void) {
        closeCamera()
        self.camera = camera
        cameraTask = Task { [weak self, events = camera.events] in
            for await event in events {
                guard let self, self.camera === camera else { return }
                onEvent(event)
            }
        }
    }

    /// Turns the camera off, whoever sees it.
    func closeCamera() {
        camera?.close()
        camera = nil
        cameraTask?.cancel()
        negotiation?.hide(.camera)
    }

    /// Takes `screen` in the place of the one before, with the one reader of its events.
    func open(_ screen: any CallScreen, onEvent: @escaping @MainActor (CallScreenEvent) -> Void) {
        closeScreen()
        self.screen = screen
        screenTask = Task { [weak self, events = screen.events] in
            for await event in events {
                guard let self, self.screen === screen else { return }
                onEvent(event)
            }
        }
    }

    /// Stops sharing the screen, or asking for one, whoever sees it.
    func closeScreen() {
        screen?.close()
        screen = nil
        screenTask?.cancel()
        negotiation?.hide(.screen)
    }

    func close() {
        negotiation?.close()
        closeCamera()
        closeScreen()
        media.close()
        eventTask?.cancel()
        relays?.cancel()
    }
}

/// What the account's server offers to get through to a peer.
struct CallRelays {
    let servers: [CallICEServer]
    /// When the first credentials stop working.
    let expiresAt: Date?

    init(_ services: [ExternalServicesModule.Service]) {
        self.servers = services.compactMap(CallICEServer.init)
        self.expiresAt = services.compactMap { $0.credentials?.expires.flatMap(Date.init(xmppTimestamp:)) }.min()
    }

    var hasRelay: Bool {
        servers.contains(where: \.isRelay)
    }
}

/// How one call may reach its peer. The engine and the signalling both follow this one decision.
struct CallAccess {
    private(set) var network: CallNetworkAccess
    private(set) var expiresAt: Date?

    init(relays: CallRelays?, allowsDirectConnection: Bool) {
        self.network = CallNetworkAccess(servers: relays?.servers ?? [], allowsDirectConnection: allowsDirectConnection)
        self.expiresAt = relays?.expiresAt
    }

    func hasExpired(at date: Date) -> Bool {
        expiresAt.map { $0 <= date } ?? false
    }

    /// Takes fresh credentials, unless they would leave a call without the relay it needs.
    mutating func renew(with relays: CallRelays) {
        guard network.allowsDirectConnection || relays.hasRelay else { return }
        network = CallNetworkAccess(servers: relays.servers, allowsDirectConnection: network.allowsDirectConnection)
        expiresAt = relays.expiresAt
    }
}
