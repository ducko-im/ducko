import DuckoTestSupport
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// One side of a call: a negotiation with a scripted engine, on top of the real signalling. Its stanzas go to `peer`, or
/// nowhere, when the test plays the peer itself.
@MainActor
final class CallSide {
    static let callID = "call-1"

    let jid: FullJID
    let media: ScriptedCallMedia
    let clock = ManualClock()
    private(set) var negotiation: CallNegotiation?
    private(set) var failures: [CallEndReason] = []
    /// Why the camera had to go off.
    private(set) var problems: [CallVideoRefusal] = []
    private(set) var isCameraShown = false
    private(set) var peerPicture: (any CallPicture)?
    private(set) var camera: ScriptedCamera?
    /// Why the screen could not be shared any longer.
    private(set) var screenProblems: [CallVideoRefusal] = []
    private(set) var isScreenShown = false
    private(set) var peerScreen: (any CallPicture)?
    private(set) var screen: ScriptedScreen?
    /// What this side sent since the call was set up, in short, see `summary(of:)`.
    private(set) var sent: [String] = []
    /// The last of `sent` that is not an answer. A peer that is a `CallSide` too can say something at any time, and the answer
    /// to it then comes last.
    var lastSaid: String? {
        sent.last { $0 != "result" }
    }

    private var sentIDs: [String?] = []
    private var sentStanzas: [DuckoXMPP.XMLElement] = []

    /// Keeps this side's stanzas on their way while set.
    var isHeld = false {
        didSet { deliver() }
    }

    private(set) weak var peer: CallSide?
    private let sessions: JingleCallSessions
    private let callModule: JingleCallModule
    private let jingleModule: JingleModule
    private var onTheWay: [XMPPIQ] = []

    init(_ name: String, bundles: Bool = true, peerTakesTwoVideos: Bool = false) throws {
        self.jid = try #require(FullJID.parse("\(name)@example.com/mac"))
        self.media = ScriptedCallMedia(name: name, bundles: bundles)
        self.sessions = JingleCallSessions(timing: JingleCallTiming(now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep(for: $0) }))
        self.callModule = JingleCallModule(sessions: sessions)
        self.jingleModule = JingleModule(callModule: callModule)
        self.negotiation = CallNegotiation(
            callID: Self.callID, sessions: sessions, media: media, sleep: { [clock] in try await clock.sleep(for: $0) },
            takesTwoVideos: { peerTakesTwoVideos }, onVideoChange: { [weak self] in self?.videoChanged($0) }, onFailure: { [weak self] in self?.failures.append($0) }
        )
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
                self?.negotiation?.receive(event)
            }
        }
        Task { [weak self, events = media.events] in
            for await event in events {
                if case let .pictureArrived(contentName) = event { self?.negotiation?.pictureArrived(in: contentName) }
            }
        }
    }

    // MARK: - Pictures

    private func videoChanged(_ change: CallVideoChange) {
        switch change {
        case .agreed: break
        case .shown(.camera): isCameraShown = true
        case .shown(.screen): isScreenShown = true
        case let .refused(.camera, refusal):
            problems.append(refusal)
            camera?.close()
            isCameraShown = false
        case let .refused(.screen, refusal):
            screenProblems.append(refusal)
            screen?.close()
            isScreenShown = false
        case let .peerPicture(.camera, picture): peerPicture = picture
        case let .peerPicture(.screen, picture): peerScreen = picture
        }
    }

    /// Turns a new camera on, as after the user confirmed its preview.
    func turnCameraOn() {
        let camera = ScriptedCamera(id: nil)
        self.camera = camera
        negotiation?.show(camera.picture, as: .camera)
    }

    func turnCameraOff() {
        camera?.close()
        isCameraShown = false
        negotiation?.hide(.camera)
    }

    /// Shares a new screen, as after the user chose it.
    func share() {
        let screen = ScriptedScreen()
        self.screen?.close()
        self.screen = screen
        negotiation?.show(screen.picture, as: .screen, replacingCamera: negotiation?.videoLimit == 1)
    }

    func stopSharing() {
        screen?.close()
        isScreenShown = false
        negotiation?.hide(.screen)
    }

    // MARK: - Setting up a Call

    /// A call between two Ducko sides that is negotiated, with nothing sent since.
    static func connected(bundles: Bool = true, twoVideos: Bool = false) async throws -> (caller: CallSide, callee: CallSide) {
        let caller = try CallSide("caller", bundles: bundles, peerTakesTwoVideos: twoVideos)
        let callee = try CallSide("callee", peerTakesTwoVideos: twoVideos)
        caller.peer = callee
        callee.peer = caller
        callee.expectOffer(from: caller.jid)
        caller.place(to: callee.jid)
        // The caller's result for the acceptance is queued before the engine takes the answer, but can be sent after it.
        try await eventually { caller.media.isStable && caller.media.applied.count == 1 && caller.sent.last == "result" }
        for side in [caller, callee] {
            side.sent = []
            side.sentIDs = []
        }
        return (caller, callee)
    }

    func place(to peer: FullJID) {
        _ = sessions.propose([.audio], id: Self.callID, to: peer.bareJID)
        negotiation?.offer(to: peer, policy: .all)
    }

    func expectOffer(from caller: FullJID) {
        sessions.proceed(Self.callID, to: caller, policy: .all)
    }

    /// Makes the engine find an address for the credentials `ufrag`.
    func find(_ ufrag: String) {
        negotiation?.receive(CallICECandidate(contentName: "0", line: "\(JingleXML.hostCandidateLine) ufrag \(ufrag)"))
    }

    /// The id of the request that `sent` calls `summary`.
    func requestID(of summary: String) throws -> String {
        try #require(sent.lastIndex(of: summary).flatMap { sentIDs[$0] })
    }

    /// The categories of the videos in the last request to do `action`.
    func categories(in action: String) -> [String] {
        let jingle = sentStanzas.compactMap { $0.child(named: "jingle") }.last { $0.attribute("action") == action }
        return jingle?.children(named: "content").flatMap { content in
            content.child(named: "description")?.children(named: "category").compactMap { $0.attribute("name") } ?? []
        } ?? []
    }

    // MARK: - The Way to the Peer

    private func carry(_ stanza: DuckoXMPP.XMLElement) {
        guard stanza.name == "iq" else { return }
        #expect(!CallXML.breaksVideoRule(stanza), "A video is never removed or narrowed: \(stanza.xmlString)")
        sent.append(Self.summary(of: stanza))
        sentIDs.append(stanza.attribute("id"))
        sentStanzas.append(stanza)
        onTheWay.append(XMPPIQ(element: stanza))
        deliver()
    }

    private func deliver() {
        while !isHeld, !onTheWay.isEmpty {
            let iq = onTheWay.removeFirst()
            peer?.receive(iq, from: jid)
        }
    }

    func receive(_ iq: XMPPIQ, from sender: FullJID) {
        var element = iq.element
        element.setAttribute("from", value: sender.description)
        let iq = XMPPIQ(element: element)
        _ = try? iq.isSet ? jingleModule.handleIQ(iq) : callModule.handleIQ(iq)
    }

    /// `restart <ufrag>` and `candidate <ufrag>` for the two kinds of transport-info, `mute <name>` and `unmute <name>`, the
    /// action of any other request with the names of its contents, unless it begins or ends the session, `result`, and the
    /// condition of an error.
    private static func summary(of iq: DuckoXMPP.XMLElement) -> String {
        // An error repeats the request it refuses.
        if let error = iq.child(named: "error") {
            return error.child(named: "tie-break", namespace: XMPPNamespaces.jingleErrors)?.name ?? XMPPStanzaError.parse(from: error)?.condition.rawValue ?? "error"
        }
        if let jingle = iq.child(named: "jingle") {
            let transport = jingle.child(named: "content")?.child(named: "transport")
            let action = jingle.attribute("action") ?? ""
            if action.hasPrefix("content-") { return ([action] + jingle.children(named: "content").compactMap { $0.attribute("name") }).joined(separator: " ") }
            for name in ["mute", "unmute"] {
                if let info = jingle.child(named: name) { return "\(name) \(info.attribute("name") ?? "")" }
            }
            guard action == "transport-info", let ufrag = transport?.attribute("ufrag") else { return action }
            return transport?.child(named: "candidate") == nil ? "restart \(ufrag)" : "candidate \(ufrag)"
        }
        return "result"
    }
}

/// The stanzas of an app the test plays itself.
@MainActor
struct ScriptedCaller {
    let side: CallSide
    let jid: FullJID

    /// Calls `side` with `contents` and waits until it accepted.
    static func calling(_ side: CallSide, contents: String) async throws -> ScriptedCaller {
        let caller = try ScriptedCaller(side: side, jid: #require(FullJID.parse("peer@example.com/phone")))
        side.expectOffer(from: caller.jid)
        try caller.send("session-initiate", contents)
        try await eventually { side.sent.contains("session-accept") }
        return caller
    }

    /// Has `side` call it and waits for the offer.
    static func called(by side: CallSide) async throws -> ScriptedCaller {
        let callee = try ScriptedCaller(side: side, jid: #require(FullJID.parse("peer@example.com/phone")))
        side.place(to: callee.jid)
        try await eventually { side.sent == ["session-initiate"] }
        return callee
    }

    func send(_ action: String, _ contents: String) throws {
        try receive("<iq type='set' id='\(action)'><jingle xmlns='urn:xmpp:jingle:1' action='\(action)' sid='\(CallSide.callID)'>\(contents)</jingle></iq>")
    }

    /// Answers the request `id` of the side, with `error` or a result.
    func answer(_ id: String, error: String? = nil) throws {
        try receive("<iq type='\(error == nil ? "result" : "error")' id='\(id)'>\(error ?? "")</iq>")
    }

    private func receive(_ xml: String) throws {
        let events = XMPPStreamParser().parse(Array((testServerStreamOpen + xml).utf8))
        for case let .stanzaReceived(element) in events {
            side.receive(XMPPIQ(element: element), from: jid)
        }
    }
}

enum CallXML {
    static let bundle = JingleXML.bundle("0")

    /// Whether `stanza` asks for what this side never may: to remove a content, or to add one or change it to less than both ways.
    static func breaksVideoRule(_ stanza: DuckoXMPP.XMLElement) -> Bool {
        guard let jingle = stanza.child(named: "jingle"), stanza.attribute("type") == "set" else { return false }
        switch jingle.attribute("action") {
        case "content-remove": return true
        case "content-add", "content-modify": return !jingle.children(named: "content").allSatisfy { $0.attribute("senders") == "both" }
        default: return false
        }
    }

    static func candidates(_ count: Int) -> String {
        (0 ..< count).map { JingleXML.hostCandidate(foundation: "\($0)") }.joined()
    }

    static func audio(setup: String = "actpass", ufrag: String = "peer1") -> String {
        content(media: "audio", codec: "<payload-type id='111' name='opus' clockrate='48000' channels='2'/>", setup: setup, ufrag: ufrag)
    }

    static func video(
        name: String = "1", creator: String = "initiator", senders: String? = nil, category: String? = nil, setup: String = "actpass", ufrag: String = "peer1"
    ) -> String {
        let category = category.map { "<category xmlns='urn:xmpp:jingle:apps:category:0' name='\($0)'/>" } ?? ""
        return content(
            name: name, creator: creator, senders: senders, media: "video", codec: category + "<payload-type id='96' name='VP8' clockrate='90000'/>", setup: setup,
            ufrag: ufrag
        )
    }

    /// A content as a content-modify, content-reject or content-remove names it.
    static func reference(_ name: String, creator: String = "initiator", senders: String? = nil) -> String {
        "<content creator='\(creator)' name='\(name)'\(senders.map { " senders='\($0)'" } ?? "")/>"
    }

    private static func content(
        name: String = "0", creator: String = "initiator", senders: String? = nil, media: String, codec: String, setup: String, ufrag: String
    ) -> String {
        let fingerprint = Array(repeating: "CD", count: 32).joined(separator: ":")
        return """
        <content creator='\(creator)' name='\(name)'\(senders.map { " senders='\($0)'" } ?? "")>\
        <description xmlns='urn:xmpp:jingle:apps:rtp:1' media='\(media)'>\(codec)<rtcp-mux/></description>\
        \(transport(ufrag, "<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='sha-256' setup='\(setup)'>\(fingerprint)</fingerprint>"))\
        </content>
        """
    }

    /// What a transport-info says about the audio.
    static func update(_ ufrag: String, candidates count: Int = 0, name: String = "0") -> String {
        "<content creator='initiator' name='\(name)'>\(transport(ufrag, candidates(count)))</content>"
    }

    private static func transport(_ ufrag: String, _ children: String) -> String {
        "<transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='\(ufrag)' pwd='0123456789abcdefghijkl'>\(children)</transport>"
    }
}
