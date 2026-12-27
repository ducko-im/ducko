import DuckoTestSupport
import Foundation
import Synchronization
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// What a test decides about an account, its contacts and its server.
@MainActor
final class ScriptedCallAccounts: CallAccounts {
    let own: BareJID
    var isConnected = true
    var isDoNotDisturb = false
    var contacts: Set<BareJID> = []
    var muted: Set<BareJID> = []
    var rooms: Set<BareJID> = []
    var takesVideo: Bool? = true
    /// The devices that show a camera and a screen next to each other.
    var devicesWithTwoVideos: Set<FullJID> = []
    /// What the server offers, or nil when it cannot be asked.
    var services: [ExternalServicesModule.Service]? = []
    /// How often the server was asked for its services.
    private(set) var serviceRequests = 0
    /// How many of these requests the server has not answered.
    private(set) var openServiceRequests = 0
    /// Holds the answer about the contact list until it is signalled.
    var contactsHold: AsyncSemaphore?
    /// Never answers when the server is asked for its services.
    var servicesHang = false
    /// Holds the server's answer about its services until it is signalled.
    var servicesHold: AsyncSemaphore?
    var send: (any XMPPStanza) -> Void = { _ in }

    init(own: BareJID) {
        self.own = own
    }

    func isConnected(_: UUID) -> Bool {
        isConnected
    }

    func address(of _: UUID) -> BareJID? {
        own
    }

    func isDoNotDisturb(_: UUID) -> Bool {
        isDoNotDisturb
    }

    func archiveID(of _: XMPPMessage, accountID _: UUID) -> String? {
        nil
    }

    func isRoom(_ jid: BareJID, accountID _: UUID) -> Bool {
        rooms.contains(jid)
    }

    func canBeCalled(_ jid: BareJID, accountID _: UUID) -> Bool {
        isConnected && !rooms.contains(jid)
    }

    func askForCallSupport(of _: BareJID, accountID _: UUID) async {}

    func takesVideo(_: FullJID, accountID _: UUID) -> Bool? {
        takesVideo
    }

    func takesTwoVideos(_ device: FullJID, accountID _: UUID) -> Bool {
        devicesWithTwoVideos.contains(device)
    }

    func isMuted(_ jid: BareJID, accountID _: UUID) async -> Bool {
        muted.contains(jid)
    }

    func isContact(_ jid: BareJID, accountID _: UUID, within _: Duration) async -> Bool {
        await contactsHold?.wait()
        return contacts.contains(jid)
    }

    func services(accountID _: UUID) async throws -> [ExternalServicesModule.Service] {
        serviceRequests += 1
        openServiceRequests += 1
        defer { openServiceRequests -= 1 }
        if servicesHang { await AsyncSemaphore().wait() }
        await servicesHold?.wait()
        guard let services else { throw XMPPClientError.timeout }
        return services
    }

    func send(_ stanza: any XMPPStanza, accountID _: UUID) async throws {
        guard isConnected else { throw XMPPClientError.notConnected }
        send(stanza)
    }
}

final class ScriptedCallEngine: CallMediaEngine {
    private struct State {
        var allowsMicrophone = true
        var hold: AsyncSemaphore?
        var cameras: [ScriptedCamera] = []
        var screens: [ScriptedScreen] = []
        var microphoneRequests = 0
        var sessions: [ScriptedCallMedia] = []
    }

    private let name: String
    private let state = Mutex(State())

    init(name: String) {
        self.name = name
    }

    var sessions: [ScriptedCallMedia] {
        state.withLock(\.sessions)
    }

    var microphoneRequests: Int {
        state.withLock(\.microphoneRequests)
    }

    func allowMicrophone(_ isAllowed: Bool, after hold: AsyncSemaphore? = nil) {
        state.withLock {
            $0.allowsMicrophone = isAllowed
            $0.hold = hold
        }
    }

    func requestMicrophoneAccess() async -> Bool {
        let (isAllowed, hold) = state.withLock { state in
            state.microphoneRequests += 1
            return (state.allowsMicrophone, state.hold)
        }
        await hold?.wait()
        return isAllowed
    }

    /// Every camera that was opened.
    var cameras: [ScriptedCamera] {
        state.withLock(\.cameras)
    }

    /// Every screen the user was asked for.
    var screens: [ScriptedScreen] {
        state.withLock(\.screens)
    }

    func requestCameraAccess() async -> Bool {
        true
    }

    func openCamera(_ id: String?) -> any CallCamera {
        let camera = ScriptedCamera(id: id)
        state.withLock { $0.cameras.append(camera) }
        return camera
    }

    func openScreen() -> any CallScreen {
        let screen = ScriptedScreen()
        state.withLock { $0.screens.append(screen) }
        return screen
    }

    func makeSession() -> any CallMediaSession {
        state.withLock { state in
            let session = ScriptedCallMedia(name: "\(name)-\(state.sessions.count + 1)-", requiresNetwork: true)
            state.sessions.append(session)
            return session
        }
    }
}

/// How the service tells a call's record about it, in short.
struct CallRow: Equatable {
    var callIDs: Set<String>
    var direction: Call.Direction
    var isAnsweredHere = false
    var ending: CallEnding?
    var hasRung = false
    /// How many endings were reported, which is never more than one.
    var endings = 0
}

/// One device of a user: the real call service and signalling, with a scripted engine, and a network that hands on what
/// it sends to `onSend`.
@MainActor
final class CallDevice {
    let accountID: UUID
    let service: CallService
    let accounts: ScriptedCallAccounts
    let engine: ScriptedCallEngine
    let clock: ManualClock
    private(set) var jid: FullJID
    /// What this device sent, in short, see `summary(of:)`.
    private(set) var sent: [String] = []
    private(set) var sentStanzas: [DuckoXMPP.XMLElement] = []
    /// The record of each call, by its local id.
    private(set) var rows: [UUID: CallRow] = [:]
    private(set) var changes: [CallChange] = []
    var onSend: ((DuckoXMPP.XMLElement) -> Void)?
    var onChange: ((Call, CallChange) -> Void)?
    /// Takes each event after the call service did.
    var onReceive: ((XMPPEvent) async -> Void)?

    private let sessions: JingleCallSessions
    private let preferences = PreferencesFixture()
    private var modules: (call: JingleCallModule, jingle: JingleModule)?
    private let events: AsyncStream<XMPPEvent>.Continuation
    private let emittedCount = Mutex(0)
    private var receivedCount = 0
    private let start: (date: Date, instant: ContinuousClock.Instant)
    nonisolated static let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    /// `callID` makes the ids of the calls this device places, counted from 1.
    init(
        _ jid: String, accountID: UUID = UUID(), contacts: [String] = ["bob@example.com"], hasEngine: Bool = true, clock: ManualClock = ManualClock(isHeld: true),
        callID: @escaping (Int) -> String = { "own-\($0)" }
    ) throws {
        self.jid = try #require(FullJID.parse(jid))
        self.accountID = accountID
        self.clock = clock
        self.start = (Self.startDate, clock.now)
        self.accounts = ScriptedCallAccounts(own: self.jid.bareJID)
        accounts.contacts = Set(contacts.compactMap(BareJID.parse))
        self.engine = ScriptedCallEngine(name: self.jid.resourcePart)
        let sessions = JingleCallSessions(timing: JingleCallTiming(
            goodbyeLimit: .seconds(1_000_000), now: { clock.now }, sleep: { try await clock.sleep(for: $0) }
        ))
        self.sessions = sessions
        let count = Mutex(0)
        self.service = CallService(
            engine: hasEngine ? engine : nil,
            preferences: CallPreferences(defaults: preferences.defaults),
            clock: CallClock(now: { clock.now }, date: { [start] in start.date + (clock.now - start.instant) }, sleep: { try await clock.sleep(for: $0) }),
            makeSessions: { sessions },
            makeCallID: { callID(count.withLock { $0 += 1; return $0 }) }
        )
        let (stream, continuation) = AsyncStream.makeStream(of: XMPPEvent.self)
        self.events = continuation
        service.accounts = accounts
        accounts.send = { [weak self] in self?.carry($0.element) }
        service.onCallChanged = { [weak self] in self?.record($0, $1) }
        Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                service.receiveCallEvent(event, accountID: self.accountID)
                await onReceive?(event)
                receivedCount += 1
            }
        }
        connect(resumed: false)
        service.finishCatchUp(with: [], coverage: .noArchive, accountID: accountID)
    }

    private func record(_ call: Call, _ change: CallChange) {
        changes.append(change)
        onChange?(call, change)
        // As the store does, a call that comes back from the archive finds the row it has.
        let id = rows.first { $0.value.callIDs.contains(call.callID) }?.key ?? call.id
        var row = rows[id] ?? CallRow(callIDs: [], direction: call.direction)
        row.callIDs.formUnion([call.callID] + call.lostCallIDs)
        row.direction = call.direction
        row.hasRung = row.hasRung || call.hasRung
        switch change {
        case .began, .merged, .becameVideo: break
        case .answered: row.isAnsweredHere = true
        case let .ended(ending):
            row.ending = ending
            row.endings += 1
        }
        rows[id] = row
    }

    // MARK: - What a Test Looks at

    var current: Call? {
        service.current
    }

    var phase: Call.Phase? {
        current?.phase
    }

    var media: ScriptedCallMedia? {
        engine.sessions.last
    }

    var hasClosedItsMedia: Bool {
        engine.sessions.allSatisfy(\.isClosed)
    }

    var date: Date {
        start.date + (clock.now - start.instant)
    }

    /// The record of the call `callID`.
    func row(_ callID: String) -> CallRow? {
        rows.values.first { $0.callIDs.contains(callID) }
    }

    func outcome(_ callID: String) -> CallOutcome? {
        row(callID)?.ending?.outcome
    }

    func clearSent() {
        sent = []
        sentStanzas = []
    }

    // MARK: - The User

    /// Runs what a button starts, with whatever comes before its first wait done on return.
    @discardableResult
    func press(_ action: @escaping @MainActor (CallService) async throws -> Void) -> Task<Void, any Error> {
        Task.immediate { [service] in try await action(service) }
    }

    func call(_ peer: String = "bob@example.com") async throws {
        try await service.startCall(with: peer, accountID: accountID)
        await settle()
    }

    func acceptCurrent() async throws {
        try await service.accept(#require(current?.id))
        await settle()
    }

    // MARK: - The Connection

    private func connect(resumed: Bool) {
        attach(resumed: resumed)
        tellConnected(resumed: resumed)
    }

    /// Takes stanzas from here on, before the client tells that it is connected.
    private func attach(resumed: Bool) {
        let call = JingleCallModule(sessions: sessions)
        let jingle = JingleModule(callModule: call)
        let context = ModuleContext(
            sendStanza: { [weak self] stanza, onAccepted in
                onAccepted?()
                await self?.carry(stanza.element)
            },
            sendIQ: { _, _ in nil }, emitEvent: { [weak self] in self?.emit($0) }, generateID: { "id" }, connectedJID: { [jid] in jid }, domain: "example.com"
        )
        call.setUp(context)
        jingle.setUp(context)
        modules = (call, jingle)
        call.handleSessionEstablished(resumed: resumed)
    }

    private func tellConnected(resumed: Bool) {
        accounts.isConnected = true
        service.receiveCallEvent(resumed ? .streamResumed(jid) : .connected(jid), accountID: accountID)
    }

    func drop() async {
        accounts.isConnected = false
        await modules?.call.handleDisconnect()
        modules = nil
        service.receiveCallEvent(.disconnected(.connectionLost("")), accountID: accountID)
    }

    /// Resumes the stream. `early` delivers what the server had kept and the client reads before it tells of the resume. The
    /// rest is to be delivered next, and then `answerPing()`.
    func resume(after early: () async -> Void = {}) async {
        attach(resumed: true)
        await early()
        tellConnected(resumed: true)
        await settle()
    }

    /// Begins a new session under another resource. The catch-up is up to the test.
    func beginSession(as resource: String) async throws {
        jid = try #require(FullJID.parse("\(jid.bareJID)/\(resource)"))
        connect(resumed: false)
        await settle()
    }

    func answerPing() async throws {
        let ping = try #require(sentStanzas.last { $0.child(named: "ping") != nil })
        receive(XMPPIQ(type: .result, id: ping.attribute("id") ?? "").element)
        await settle()
    }

    func finishCatchUp(with archived: [ArchivedMessage] = [], coverage: CallService.ArchiveCoverage = .complete) async {
        service.finishCatchUp(with: archived, coverage: coverage, accountID: accountID)
        await settle()
    }

    private func carry(_ stanza: DuckoXMPP.XMLElement) {
        sent.append(Self.summary(of: stanza))
        sentStanzas.append(stanza)
        onSend?(stanza)
    }

    private nonisolated func emit(_ event: XMPPEvent) {
        emittedCount.withLock { $0 += 1 }
        events.yield(event)
    }

    /// Takes `stanza` as the client does: every module and the event stream see it.
    func receive(_ stanza: DuckoXMPP.XMLElement) {
        if stanza.name == "message" {
            emit(.messageReceived(XMPPMessage(element: stanza)))
        } else {
            let iq = XMPPIQ(element: stanza)
            emit(.iqReceived(iq))
            _ = try? iq.isSet ? modules?.jingle.handleIQ(iq) : modules?.call.handleIQ(iq)
        }
    }

    /// Takes a copy of `message`, which the server made at `date`.
    func receiveCarbon(of message: DuckoXMPP.XMLElement, isOwn: Bool, sentAt date: Date) {
        let forwarded = ForwardedMessage(message: XMPPMessage(element: message), timestamp: date.formatted(.iso8601))
        emit(isOwn ? .messageCarbonSent(forwarded) : .messageCarbonReceived(forwarded))
    }

    // MARK: - Others

    /// Has `sender` send a message about the call `callID` to this account. `delayedBy` tells that the server kept it.
    func hear(_ action: CallMessage.Action, _ callID: String, from sender: String = "bob@example.com/phone", delayedBy delay: Duration? = nil) async {
        var element = message(action, callID, from: sender, to: jid.bareJID.description)
        if let delay {
            let stamp = (date - TimeInterval(delay.components.seconds)).formatted(.iso8601)
            element.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": "example.com", "stamp": stamp]))
        }
        receive(element)
        await settle()
    }

    /// Has the user's phone send a message about the call `callID` to `peer`.
    func overhear(_ action: CallMessage.Action, _ callID: String, to peer: String = "bob@example.com") async {
        receiveCarbon(of: message(action, callID, from: "\(jid.bareJID)/phone", to: peer), isOwn: true, sentAt: date)
        await settle()
    }

    /// A message in the archive, sent `age` ago.
    func archived(_ action: CallMessage.Action, _ callID: String, from sender: String, to recipient: String, age: Duration) -> ArchivedMessage {
        let stamp = (date - TimeInterval(age.components.seconds)).formatted(.iso8601)
        let message = XMPPMessage(element: message(action, callID, from: sender, to: recipient))
        return ArchivedMessage(messageID: UUID().uuidString, forwarded: ForwardedMessage(message: message, timestamp: stamp))
    }

    private func message(_ action: CallMessage.Action, _ callID: String, from sender: String, to recipient: String) -> DuckoXMPP.XMLElement {
        var element = CallMessage(id: callID, action: action).message(to: JID.parse(recipient)!, stanzaID: UUID().uuidString).element
        element.setAttribute("from", value: sender)
        return element
    }

    /// Has `peer` send a Jingle request in the session of the call `callID`.
    func hearJingle(_ action: String, _ callID: String, _ contents: String = "", from peer: String = "bob@example.com/phone") async throws {
        let xml = "<iq type='set' id='\(UUID().uuidString)' from='\(peer)'><jingle xmlns='urn:xmpp:jingle:1' action='\(action)' sid='\(callID)'>\(contents)</jingle></iq>"
        for case let .stanzaReceived(element) in XMPPStreamParser().parse(Array((testServerStreamOpen + xml).utf8)) {
            receive(element)
        }
        await settle()
    }

    /// Runs the call that rings or is placed here until its media flows, with bob's phone on the other side.
    func connectCall(_ callID: String) async throws {
        switch try #require(current?.direction) {
        case .incoming:
            if case .ringingHere = phase { try await acceptCurrent() }
            try await hearJingle("session-initiate", callID, CallXML.bundle + CallXML.audio())
        case .outgoing:
            await hear(.proceed, callID)
            try await hearJingle("session-accept", callID, CallXML.bundle + CallXML.audio(setup: "active"))
        }
        await path(is: .connected)
        try #require(phase == .live)
        clearSent()
    }

    func path(is state: CallConnectionState) async {
        media?.emit(.connectionChanged(state))
        await settle()
    }

    // MARK: - Time

    func pass(_ duration: Duration) async {
        clock.advance(by: duration)
        await settle()
    }

    /// Lets everything that can run without more time or input run to its end. With `isBrief`, work that takes many turns
    /// may go on a little beyond that.
    func settle(isBrief: Bool = false) async {
        var seen = -1
        var quietRounds = 0
        while quietRounds < (isBrief ? 1 : 3) {
            for _ in 0 ..< (isBrief ? 4 : 25) {
                await Task.yield()
            }
            while isNegotiating {
                await Task.yield()
            }
            await modules?.call.prepareForDisconnect()
            let activity = emittedCount.withLock { $0 } + receivedCount + sent.count + changes.count
            quietRounds = activity == seen && emittedCount.withLock({ $0 }) == receivedCount && !isNegotiating ? quietRounds + 1 : 0
            seen = activity
        }
    }

    /// Whether the negotiation is at work, other than waiting for the test.
    private var isNegotiating: Bool {
        service.line?.negotiation?.isWorking == true && media?.isHeld == false && accounts.openServiceRequests == 0
    }

    // MARK: - Summaries

    /// A call message as its kind, its reason and whether it breaks a tie, a Jingle request as its action and reason, and
    /// `result`, `error` or `ping` for the rest.
    static func summary(of stanza: DuckoXMPP.XMLElement) -> String {
        if stanza.name == "message" {
            guard let message = CallMessage(XMPPMessage(element: stanza)) else { return "message" }
            return switch message.action {
            case .propose: "propose"
            case .ringing: "ringing"
            case .proceed: "proceed"
            case let .reject(reason, isTieBreak): words("reject", reason, isTieBreak)
            case let .retract(reason, isTieBreak): words("retract", reason, isTieBreak)
            case let .finish(reason): words("finish", reason, false)
            }
        }
        if let error = stanza.child(named: "error") {
            return error.child(named: "unknown-session", namespace: XMPPNamespaces.jingleErrors)?.name ?? "error"
        }
        if let jingle = stanza.child(named: "jingle") {
            if let info = ["mute", "unmute"].first(where: { jingle.child(named: $0) != nil }) { return info }
            return words(jingle.attribute("action") ?? "", CallEndReason(in: jingle), false)
        }
        return stanza.child(named: "ping") == nil ? "result" : "ping"
    }

    private static func words(_ name: String, _ reason: CallEndReason?, _ isTieBreak: Bool) -> String {
        [name, reason?.condition.rawValue, isTieBreak ? "tie-break" : nil].compactMap(\.self).joined(separator: " ")
    }
}

extension Date {
    static func + (date: Date, duration: Duration) -> Date {
        date + TimeInterval(duration.components.seconds) + TimeInterval(duration.components.attoseconds) / 1e18
    }
}
