import CoreVideo
import DuckoTestSupport
import os
import Synchronization
import Testing
@preconcurrency import WebRTC
@testable import DuckoCore
@testable import DuckoMedia
@testable import DuckoXMPP

/// One side of a call that negotiates by itself: the real engine, negotiation and signalling. Its stanzas go to `peer`.
@MainActor
final class NegotiatedSide {
    static let callID = "call-1"

    let jid: FullJID
    private(set) var media: CallSide!
    private(set) var negotiation: CallNegotiation!
    private(set) var camera: VideoCamera?
    private(set) var screen: SharedScreen?
    private(set) var problems: [CallVideoRefusal] = []
    private(set) var failures: [CallEndReason] = []
    /// The actions this side asked for.
    private(set) var actions: [String] = []
    /// What the user sees of the peer.
    private(set) var seen: SeenPicture?
    private(set) var seenScreen: SeenPicture?
    fileprivate(set) weak var peer: NegotiatedSide?
    /// The actions whose stanzas stay on their way, `result` among them, until this changes.
    var held: Set<String> = [] {
        didSet { deliver() }
    }

    /// While set, the peer's videos wait, as they do for the user of an app that asks first.
    var asksAboutVideos = false {
        didSet {
            guard !asksAboutVideos else { return }
            questions.forEach { negotiation.receive($0) }
            questions = []
        }
    }

    private(set) var questions: [CallSessionEvent] = []
    fileprivate var isBundled = true
    private let sessions = JingleCallSessions()
    private let callModule: JingleCallModule
    private let jingleModule: JingleModule
    private var onTheWay: [(action: String, stanza: DuckoXMPP.XMLElement)] = []

    init(_ name: String, peerTakesTwoVideos: Bool) async throws {
        self.jid = try #require(FullJID.parse("\(name)@example.com/mac"))
        self.callModule = JingleCallModule(sessions: sessions)
        self.jingleModule = JingleModule(callModule: callModule)
        self.media = try CallSide { [weak self] in await self?.take($0) }
        self.negotiation = CallNegotiation(
            callID: Self.callID, sessions: sessions, media: media.session, takesTwoVideos: { peerTakesTwoVideos },
            onVideoChange: { [weak self] in self?.videoChanged($0) }, onFailure: { [weak self] in self?.failures.append($0) }
        )
        negotiation.useNetwork(CallNetworkAccess(servers: [], allowsDirectConnection: true))
        let (events, continuation) = AsyncStream.makeStream(of: CallSessionEvent.self)
        let context = ModuleContext(
            sendStanza: { [weak self] stanza, onAccepted in
                onAccepted?()
                await self?.carry(stanza.element)
            },
            sendIQ: { _, _ in nil },
            emitEvent: { if case let .callSessionChanged(event) = $0 { continuation.yield(event) } },
            generateID: { "id" }, connectedJID: { [jid] in jid }, domain: "example.com"
        )
        callModule.setUp(context)
        jingleModule.setUp(context)
        callModule.handleSessionEstablished(resumed: false)
        Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if asksAboutVideos, case let .requested(request) = event, case .add = request.change {
                    questions.append(event)
                } else {
                    negotiation.receive(event)
                }
            }
        }
    }

    private func take(_ event: CallMediaEvent) {
        switch event {
        case let .candidateFound(candidate): negotiation.receive(candidate)
        case let .pictureArrived(contentName): negotiation.pictureArrived(in: contentName)
        case .connectionChanged, .audioRunning, .audioDevicesChanged, .speakingWhileMuted: break
        }
    }

    private func videoChanged(_ change: CallVideoChange) {
        switch change {
        case .agreed, .shown: break
        case let .refused(kind, refusal):
            problems.append(refusal)
            switch kind {
            case .camera: camera?.close()
            case .screen: screen?.close()
            }
        case let .peerPicture(.camera, picture): seen = (picture as? VideoPicture).map(SeenPicture.init)
        case let .peerPicture(.screen, picture): seenScreen = (picture as? VideoPicture).map(SeenPicture.init)
        }
    }

    // MARK: - The User

    func call(_ peer: NegotiatedSide) {
        _ = sessions.propose([.audio], id: Self.callID, to: peer.jid.bareJID)
        negotiation.offer(to: peer.jid, policy: .all)
    }

    func expectCall(from caller: NegotiatedSide) {
        sessions.proceed(Self.callID, to: caller.jid, policy: .all)
    }

    func turnCameraOn(_ id: String = "synthetic-1") {
        let camera = WebRTCCallEngine.makeSyntheticCamera(id)
        self.camera = camera
        negotiation.show(camera.picture, as: .camera)
    }

    func turnCameraOff() {
        camera?.close()
        negotiation.hide(.camera)
    }

    func share(size: CGSize = SyntheticScreenUnit.size) {
        share(on: SyntheticScreenUnit(size: size))
    }

    func share(on unit: any ScreenUnit) {
        let screen = SharedScreen(unit)
        self.screen = screen
        negotiation.show(screen.picture, as: .screen, replacingCamera: negotiation.videoLimit == 1)
    }

    func stopSharing() {
        screen?.close()
        negotiation.hide(.screen)
    }

    // MARK: - The Way to the Peer

    private func carry(_ stanza: DuckoXMPP.XMLElement) {
        guard stanza.name == "iq" else { return }
        let jingle = stanza.child(named: "jingle")
        let action = stanza.attribute("type") == "set" ? jingle?.attribute("action") : stanza.attribute("type")
        if stanza.attribute("type") == "set", let action { actions.append(action) }
        onTheWay.append((action ?? "", stanza))
        deliver()
    }

    private func deliver() {
        while let next = onTheWay.first, !held.contains(next.action), !held.contains("all") {
            onTheWay.removeFirst()
            peer?.receive(next.stanza, from: jid)
        }
    }

    /// Loses what is still on its way.
    func dropHeld() {
        onTheWay = []
        held = []
    }

    /// Takes a request with `contents` as one of the peer.
    func receive(_ action: String, _ contents: String) throws {
        let xml = "<iq type='set' id='\(action)'><jingle xmlns='urn:xmpp:jingle:1' action='\(action)' sid='\(Self.callID)'>\(contents)</jingle></iq>"
        let sender = try #require(peer?.jid)
        for case let .stanzaReceived(element) in XMPPStreamParser().parse(Array((testServerStreamOpen + xml).utf8)) {
            receive(element, from: sender)
        }
    }

    private func receive(_ stanza: DuckoXMPP.XMLElement, from sender: FullJID) {
        var stanza = isBundled ? stanza : stanza.withoutGroup
        stanza.setAttribute("from", value: sender.description)
        let iq = XMPPIQ(element: stanza)
        _ = try? iq.isSet ? jingleModule.handleIQ(iq) : callModule.handleIQ(iq)
    }

    /// How many videos the engine would offer now, used or not.
    func offeredVideos() async throws -> Int {
        try await soon("The negotiation goes on") { !negotiation.isWorking }
        let offer = try await media.session.makeOffer(restartingICE: false)
        try await media.session.rollBack()
        return offer.components(separatedBy: "m=video").count - 1
    }
}

private extension DuckoXMPP.XMLElement {
    /// The stanza as an app sends it that knows no bundles.
    var withoutGroup: DuckoXMPP.XMLElement {
        guard let jingle = child(named: "jingle") else { return self }
        var bare = DuckoXMPP.XMLElement(name: jingle.name, namespace: jingle.namespace, attributes: jingle.attributes)
        for case let .element(child) in jingle.children where child.name != "group" {
            bare.addChild(child)
        }
        var stanza = DuckoXMPP.XMLElement(name: name, namespace: namespace, attributes: attributes)
        for case let .element(child) in children {
            stanza.addChild(child.name == "jingle" ? bare : child)
        }
        return stanza
    }
}

@MainActor
struct NegotiatedCall {
    let caller: NegotiatedSide
    let callee: NegotiatedSide

    /// Connects an audio call. Without `isBundled` neither side hears of a bundle, as in a call with Dino.
    init(isBundled: Bool = true, twoVideos: Bool = false) async throws {
        self.caller = try await NegotiatedSide("caller", peerTakesTwoVideos: twoVideos)
        self.callee = try await NegotiatedSide("callee", peerTakesTwoVideos: twoVideos)
        caller.peer = callee
        callee.peer = caller
        for side in [caller, callee] {
            side.isBundled = isBundled
        }
        callee.expectCall(from: caller)
        caller.call(callee)
        try await soon("The sides did not connect") {
            caller.media.connectionStates.last == .connected && callee.media.connectionStates.last == .connected
        }
        try await expectTone()
    }

    func close() {
        for side in [caller, callee] {
            side.camera?.close()
            side.screen?.close()
            side.negotiation.close()
            side.media.session.close()
        }
    }

    /// Checks that what one side records from now on arrives at the other, in both directions.
    func expectTone(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for side in [caller, callee] {
            _ = side.media.audio.takePeak()
            try await soon("\(side.jid) hears nothing", sourceLocation: sourceLocation) { (side.media.audio.takePeak() ?? 0) > 2000 }
        }
    }

    /// The credentials of all paths over which both sides reach each other.
    func pathCredentials() async throws -> Set<String> {
        try await Set(paths().flatMap { [$0.own, $0.peer] })
    }

    /// Whether both sides reach each other over a path that has none of `credentials`.
    func hasPath(without credentials: Set<String>) async throws -> Bool {
        try await paths().contains { credentials.isDisjoint(with: [$0.own, $0.peer]) }
    }

    private func paths() async throws -> Set<MediaPath> {
        try await caller.media.session.paths(sharedWith: callee.media.session)
    }

    func expectNoTrouble(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(caller.failures.isEmpty && callee.failures.isEmpty, sourceLocation: sourceLocation)
        #expect(caller.problems.isEmpty && callee.problems.isEmpty, sourceLocation: sourceLocation)
    }
}

/// Notes what a picture shows, by the color most of it has.
final class SeenPicture: Sendable {
    enum Color: Equatable {
        case blue, orange, green, black, other
    }

    private struct State {
        var color: Color?
        var frames = 0
        var size: CGSize?
        // periphery:ignore - Held to keep the frames coming
        var watch: VideoPictureWatch?
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(_ picture: VideoPicture) {
        let watch = picture.watch { [weak self] frame in
            let color = Self.color(of: frame)
            self?.state.withLock {
                $0.color = color
                $0.frames += 1
                $0.size = frame.uprightSize
            }
        }
        state.withLockUnchecked { $0.watch = watch }
    }

    var color: Color? {
        state.withLock { $0.color }
    }

    var frames: Int {
        state.withLock { $0.frames }
    }

    var size: CGSize? {
        state.withLock { $0.size }
    }

    /// Reads the color along the lines of the frame's middle, and black only when no bright bar is left.
    private static func color(of frame: RTCVideoFrame) -> Color {
        let planes = frame.buffer.toI420()
        func mean(_ data: UnsafePointer<UInt8>, _ stride: Int32, _ width: Int32, _ height: Int32) -> Int {
            let row = data + Int(stride) * Int(height / 2)
            return (0 ..< Int(width)).reduce(0) { $0 + Int(row[$1]) } / Int(width)
        }
        let brightness = mean(planes.dataY, planes.strideY, planes.width, planes.height)
        let blue = mean(planes.dataU, planes.strideU, planes.chromaWidth, planes.chromaHeight)
        let red = mean(planes.dataV, planes.strideV, planes.chromaWidth, planes.chromaHeight)
        return switch (blue, red) {
        case (170..., ..<110): .blue
        case (..<80, 160...): .orange
        case (..<110, ..<110): .green
        case (120 ... 136, 120 ... 136) where brightness < 24: .black
        default: .other
        }
    }
}
